#if DEBUG || SELFTEST
import AppKit
import FlotionAI
import FlotionCore
import FlotionEditor
import SwiftUI
import WebKit

/// An in-process UI smoke test, run with `FLOTION_SELFTEST=<output dir>`.
///
/// It types through the real text views and key bindings, checks the model and the
/// database, and renders the window to PNG files. It needs no accessibility or
/// screen-recording permission, so it runs anywhere the app can launch.
@MainActor
enum SelfTest {
    /// A fake clock for the Flow player: `flowClock.step()` advances 20 ms, `stall(ms)` jumps in one frame.
    private static let flowClock = """
        let now = 0, frames = [], timers = [], serial = 0;
        performance.now = () => now;
        window.requestAnimationFrame = callback => { frames.push(callback); return ++serial; };
        window.setTimeout = (callback, delay) => { const id = ++serial; timers.push({ id, at: now + delay, callback }); return id; };
        window.clearTimeout = id => { timers = timers.filter(t => t.id !== id); };
        window.flowClock = { step: () => {
          now += 20;
          const pending = frames; frames = []; pending.forEach(f => f(now));
          const due = timers.filter(t => t.at <= now); timers = timers.filter(t => t.at > now);
          due.forEach(t => t.callback());
        }, stall: ms => {
          now += ms;
          const pending = frames; frames = []; pending.forEach(f => f(now));
        } };
        """

    /// Runs concurrent fan-out and fan-in without wall-clock waits; WebKit still supplies real SVG geometry.
    private static func checkFlowSequence(web: WKWebView, output: URL, check: (Bool, String) -> Void) async {
        let source = """
            flow right
            a: Source
            b: Relay
            c: Worker
            d: Join
            a -> b -> c -> d
            a -> d {style: dashed}
            step "Ready"
            step "Concurrent"
              send a -> d: long
              send a -> b: fanout
              send c -> d: short
              tag b, d: arrived
              mark d: good
            step "Finished"
            """
        guard let scene = try? FlowScene(source: source) else {
            check(false, "the concurrent-sends fixture parses")
            return
        }
        let originalFrame = web.frame
        web.setFrameSize(NSSize(width: 720, height: scene.displayHeight(forWidth: 720)))
        defer { web.frame = originalFrame }
        for reduced in [false, true] {
            let setup = "window.flowReduced = \(reduced); window.matchMedia = () => ({ matches: \(reduced) });\n" + flowClock
            let html = DiagramTemplate.flowDocument(scene).replacingOccurrences(of: "<script>", with: "<script>" + setup)
            web.loadHTMLString(html, baseURL: nil)
            for _ in 0..<100 {
                if (try? await web.evaluateJavaScript("window.flowReduced === \(reduced) && !!window.flowClock && !!window.flotion") as? Bool) == true { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            let result = try? await web.evaluateJavaScript("""
                (() => {
                  const scene = JSON.parse(document.getElementById('scene').textContent);
                  const nodes = [...document.querySelectorAll('.node')];
                  const edges = [...document.querySelectorAll('.edge')], labels = [...document.querySelectorAll('.elabel')];
                  const arrived = i => nodes[i].querySelector('.tag').textContent === 'arrived';
                  const joinUpdated = () => arrived(3) && nodes[3].dataset.tone === 'good';
                  const joinPending = () => nodes[3].querySelector('.tag').textContent === '' && !nodes[3].dataset.tone;
                  const running = e => e.getAnimations().some(a => a.playState === 'running');
                  const lit = k => edges[k].classList.contains('live') && labels[k].classList.contains('live');
                  const unlit = k => !edges[k].classList.contains('live') && !labels[k].classList.contains('live');
                  // Every node and arrow shows exactly the given step's resolved state.
                  const matches = i => {
                    const step = scene.steps[i];
                    return step.nodes.every((s, k) => {
                      const n = nodes[k];
                      return n.classList.contains('off') === !s.on && n.classList.contains('dim') === s.dim &&
                        n.querySelector('.label').textContent === s.label && n.querySelector('.tag').textContent === s.tag &&
                        (n.dataset.tone ?? null) === (s.tone ?? null);
                    }) && step.edges.every((s, k) =>
                      edges[k].classList.contains('off') === !s.on && edges[k].classList.contains('dim') === s.dim &&
                      ['hi', 'lo', 'both', 'none'].every(h => edges[k].classList.contains('at-' + h) === (s.heads === h)) &&
                      labels[k].textContent === s.label && (s.live ? lit(k) : unlit(k)));
                  };
                  const initial = matches(0);
                  window.flotion.go(1);
                  // sends: 0 = a->d (long), 1 = a->b (short fan-out from a), 2 = c->d (short fan-in to d).
                  const sends = scene.steps[1].sends, senders = [0, 0, 2];
                  const sendDots = [...document.querySelectorAll('.token')];
                  // Carrying edges stay unlit until departure, then light up together.
                  let liveOnDeparture = sendDots.length === sends.length && sends.every(s => unlit(s.edge)) && unlit(1);
                  let departedTogether = true;
                  let emits = true, responds = true, landings = 0, growsIn = true, absorbs = true, absorbing = false;
                  const departed = new Set(), landed = new Set();
                  document.getElementById('play').click();
                  let maxVisible = 0, held = true, curve = false, fanInHeld = true, fanOutUpdated = true, sawEarlyArrival = false, sawEarlyFanOut = false, traveled = false;
                  let completedAt = null;
                  for (let frame = 0; frame < 400; frame++) {
                    window.flowClock.step();
                    const dots = [...document.querySelectorAll('.token')];
                    const visible = dots.filter(d => +d.getAttribute('opacity') > .5);
                    maxVisible = Math.max(maxVisible, visible.length);
                    traveled ||= visible.length > 0;
                    curve ||= visible.some(d => Math.abs(+d.getAttribute('cy') - \(scene.nodes[0].y)) > 10);
                    if (window.flotion.index() === 1) {
                      const beforeDepart = departed.size;
                      sendDots.forEach((d, j) => {
                        if (d.hasAttribute('cx') && !departed.has(j)) {
                          departed.add(j);
                          emits &&= running(nodes[senders[j]].querySelector('.ring'));
                          if (senders[j] === 0) emits &&= nodes[0].querySelector('.ring').getAnimations().length === 1;
                          growsIn &&= +d.getAttribute('r') < 3;
                        }
                        const opacity = +d.getAttribute('opacity'), r = +d.getAttribute('r');
                        if (d.isConnected && opacity > 0 && opacity < 1) { absorbing = true; absorbs &&= r >= 2 && r < 4.5; }
                        if (!d.isConnected && !landed.has(j)) {
                          landed.add(j);
                          landings++;
                          const receiver = nodes[sends[j].to];
                          responds &&= running(receiver.querySelector('.inner')) && running(receiver.querySelector('.ring'));
                        }
                      });
                      if (beforeDepart === 0 && departed.size > 0) departedTogether &&= departed.size === sends.length;
                      liveOnDeparture &&= unlit(1) && sends.every(s => departed.size > 0 ? lit(s.edge) : unlit(s.edge));
                      // Fan-out receiver b updates as soon as a->b lands; fan-in receiver d waits until a->d lands.
                      fanOutUpdated &&= arrived(1) === landed.has(1);
                      if (!landed.has(0)) {
                        fanInHeld &&= joinPending();
                        if (landed.has(1)) sawEarlyFanOut = true;
                        if (landed.has(2)) sawEarlyArrival = true;
                      } else {
                        fanInHeld &&= joinUpdated();
                      }
                    }
                    if (dots.length > 0) {
                      held &&= window.flotion.index() === 1;
                    } else if (completedAt === null) completedAt = frame;
                    if (completedAt !== null && frame - completedAt < 50) held &&= window.flotion.index() === 1;
                  }
                  const finished = maxVisible >= 2 && held && curve && fanInHeld && fanOutUpdated && sawEarlyArrival &&
                    sawEarlyFanOut && traveled && completedAt !== null && arrived(1) && joinUpdated() &&
                    !document.querySelector('.message-trail') && window.flotion.index() === 2;
                  const after = matches(2);
                  // A seek the moment a message lands cancels the receiver's bump and pulse.
                  window.flotion.go(0);
                  window.flotion.go(1);
                  let landing = false;
                  for (let i = 0; i < 100 && !landing; i++) {
                    window.flowClock.step();
                    landing = running(nodes[1].querySelector('.inner')) && running(nodes[3].querySelector('.inner'));
                  }
                  const preSeekAnimations = nodes.flatMap(n =>
                    [...n.querySelector('.inner').getAnimations(), ...n.querySelector('.ring').getAnimations()]);
                  const arrivalAnimations = [nodes[1], nodes[3]].flatMap(n =>
                    [...n.querySelector('.inner').getAnimations(), ...n.querySelector('.ring').getAnimations()]);
                  window.flotion.go(0);
                  // go(0) cancels every pre-seek animation, then starts a fresh change pulse on b because its early tag clears.
                  const cancelled = landing && arrivalAnimations.length > 0 &&
                    preSeekAnimations.every(a => a.playState !== 'running') &&
                    nodes.every(n => !running(n.querySelector('.inner')) && (n === nodes[1] || !running(n.querySelector('.ring'))));
                  // Seeks in mid-journey (both before and after an early fan-in landing) settle on the target step's own state.
                  for (let i = 0; i < 250; i++) window.flowClock.step();
                  let settled = matches(0);
                  window.flotion.go(1);
                  for (let i = 0; i < 30; i++) window.flowClock.step();
                  window.flotion.go(2);
                  for (let i = 0; i < 250; i++) window.flowClock.step();
                  settled &&= matches(2);
                  window.flotion.go(0);
                  window.flotion.go(1);
                  for (let i = 0; i < 45; i++) window.flowClock.step();
                  window.flotion.go(0);
                  window.flotion.go(1);
                  for (let i = 0; i < 300; i++) window.flowClock.step();
                  settled &&= matches(1);
                  window.flotion.go(0);
                  for (let i = 0; i < 250; i++) window.flowClock.step();
                  document.getAnimations().forEach(a => a.finish());
                  settled &&= matches(0) && window.flotion.index() === 0;
                  // The first frame lands after the whole journey, as after a stall or a hidden window.
                  window.flotion.go(1);
                  const inFlight = document.querySelectorAll('.token').length;
                  window.flowClock.stall(60000);
                  const stalled = window.flotion.index() === 1 && sends.every(s => lit(s.edge)) && arrived(1) && joinUpdated() &&
                    document.querySelectorAll('.token').length === inFlight - sends.length;
                  return { journey: finished && initial && after, live: liveOnDeparture && departedTogether && departed.size === sends.length,
                           respond: emits && responds && landings === sends.length && growsIn && absorbs && absorbing,
                           cancelled, settled, stalled };
                })()
                """) as? [String: Bool]
            let label = reduced ? " (with macOS Reduce Motion enabled)" : ""
            check(result?["journey"] == true, "concurrent fan-out and fan-in commit on the last arrival and finish before autoplay advances" + label)
            check(result?["live"] == true, "all carrying arrows stay unlit until departure, then light up together" + label)
            check(result?["respond"] == true, "concurrent messages grow out of pulsing senders and shrink into receivers that bump and pulse" + label)
            check(result?["cancelled"] == true, "a seek cancels the receiver's bump and pulse" + label)
            check(result?["settled"] == true, "seeks mid-journey settle every node and arrow on the target step's state" + label)
            check(result?["stalled"] == true, "a first frame after the whole journey still lights the arrows and lands the messages" + label)
            if !reduced {
                for (name, script) in [
                    ("06b-flow-before", "window.flotion.go(0)"),
                    // All three concurrent messages mid-flight, with the long dashed curve a third of the way round.
                    ("06c-flow-travel", "window.flotion.go(1); const longEdge = document.querySelectorAll('.edge')[3];" +
                        "for (let i = 0; i < 400 && !longEdge.classList.contains('live'); i++) window.flowClock.step();" +
                        "for (let i = 0; i < 18; i++) window.flowClock.step()")
                ] {
                    // The page's own background, so the picture reads the same on any backdrop.
                    _ = try? await web.evaluateJavaScript(script + "; document.getAnimations().forEach(a => a.finish());" +
                        "document.body.style.background = getComputedStyle(document.documentElement).getPropertyValue('--fl-bg')")
                    if let image = try? await web.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: output.appendingPathComponent("\(name).png"))
                    }
                }
            }
        }
    }

    /// Verifies forward, backward, bidirectional and undirected edges render their `.at-*` classes,
    /// point along an active `send`, and revert on the next step.
    private static func checkFlowEdgeTypes(web: WKWebView, check: (Bool, String) -> Void) async {
        let source = """
            flow right
            a: Alpha
            b: Beta
            c: Gamma
            d: Delta
            e: Epsilon
            a -> b
            b -> c {type: backward}
            c -> d {type: bidirectional}
            d -> e {type: undirected}
            step "Resting"
            step "Send"
              send a -> b: fwd
              send b -> c: bwd
              send c -> d: bi
              send e -> d: link
            step "Reverted"
            """
        guard let scene = try? FlowScene(source: source) else {
            check(false, "the edge-types fixture parses")
            return
        }
        let originalFrame = web.frame
        web.setFrameSize(NSSize(width: 720, height: scene.displayHeight(forWidth: 720)))
        defer { web.frame = originalFrame }
        let marker = "window.flowEdgeTypesReady = true;\n"
        let html = DiagramTemplate.flowDocument(scene).replacingOccurrences(of: "<script>", with: "<script>" + marker)
        web.loadHTMLString(html, baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("window.flowEdgeTypesReady === true && !!window.flotion") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let ok = try? await web.evaluateJavaScript("""
            (() => {
              const edges = [...document.querySelectorAll('.edge')];
              const states = () => edges.map(e => ['hi', 'lo', 'both', 'none'].filter(h => e.classList.contains('at-' + h)).join(','));
              const shapes = edges.length === 4 && edges.every(e =>
                e.querySelectorAll('.direction').length === 4 &&
                e.querySelectorAll('.direction.hi .head').length === 1 &&
                e.querySelectorAll('.direction.lo .head').length === 1 &&
                e.querySelectorAll('.direction.both .head').length === 2 &&
                e.querySelectorAll('.direction.none .head').length === 0
              );
              const resting = states().join('|') === 'hi|lo|both|none';
              window.flotion.go(1);
              const sending = states().join('|') === 'hi|hi|hi|lo';
              window.flotion.go(2);
              const reverted = states().join('|') === 'hi|lo|both|none';
              return shapes && resting && sending && reverted;
            })()
            """) as? Bool
        check(ok == true, "all four Flow edge types render their .at-* states, override during send and revert")
    }

    /// Steps the fake clock through messages on a forward, a backward and a flipped (loop-closing) edge.
    private static func checkFlowTypedJourneys(web: WKWebView, check: (Bool, String) -> Void) async {
        let source = """
            flow right
            a: Alpha
            b: Beta
            c: Gamma
            a -> b {type: backward}
            b -> c
            c -> a
            step "Rest"
            step "Journeys"
              send b -> a: reply
              send b -> c: call
              send c -> a: loop
            """
        let layout = FlowLayout.compute(FlowParser.parse(source).diagram)
        guard let scene = try? FlowScene(source: source), layout.edges.map(\.flipped) == [false, false, true] else {
            check(false, "the typed-journeys fixture parses with only its loop edge flipped")
            return
        }
        let originalFrame = web.frame
        web.setFrameSize(NSSize(width: 720, height: scene.displayHeight(forWidth: 720)))
        defer { web.frame = originalFrame }
        let html = DiagramTemplate.flowDocument(scene).replacingOccurrences(of: "<script>", with: "<script>" + flowClock)
        web.loadHTMLString(html, baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!window.flowClock && !!window.flotion") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let result = try? await web.evaluateJavaScript("""
            (() => {
              const scene = JSON.parse(document.getElementById('scene').textContent);
              const edges = [...document.querySelectorAll('.edge')];
              const at = k => [scene.nodes[k].x, scene.nodes[k].y];
              const gap = (p, q) => Math.hypot(p[0] - q[0], p[1] - q[1]);
              window.flotion.go(1);
              const sends = scene.steps[1].sends, senders = [1, 1, 2];
              const dots = [...document.querySelectorAll('.token')], first = [], last = [];
              for (let i = 0; i < 400 && dots.some(d => d.isConnected); i++) {
                window.flowClock.step();
                dots.forEach((d, j) => {
                  if (!d.isConnected || !d.hasAttribute('cx')) return;
                  last[j] = [+d.getAttribute('cx'), +d.getAttribute('cy')];
                  first[j] ??= last[j];
                });
              }
              return sends.map((send, j) => {
                const edge = edges[send.edge], side = edge.classList.contains('at-hi') ? 'hi' : 'lo';
                const line = edge.querySelector('.direction.' + side + ' .line'), length = line.getTotalLength();
                const ends = [line.getPointAtLength(0), line.getPointAtLength(length)].map(p => [p.x, p.y]);
                const [from, to] = gap(ends[0], at(senders[j])) < gap(ends[1], at(senders[j])) ? ends : [ends[1], ends[0]];
                return dots.length === sends.length && !dots[j].isConnected && first[j] && last[j] &&
                  gap(first[j], from) < 4 && gap(last[j], to) < 4 &&
                  gap(first[j], at(senders[j])) < gap(first[j], at(send.to)) && gap(last[j], at(send.to)) < gap(last[j], at(senders[j]));
              });
            })()
            """) as? [Bool]
        check(result == [true, true, true],
              "messages on forward, backward and flipped loop edges start at the sender and land at the receiver, got \(String(describing: result))")
    }

    /// The step line: an untitled step is shown by its number, and a station's focus ring stays inside the view.
    private static func checkFlowStations(web: WKWebView, check: (Bool, String) -> Void) async {
        // Flow source always titles its steps; a diagram built some other way may not.
        var diagram = FlowParser.parse("a: A\nb: B\na -> b\nstep \"Ask\": a\nstep \"Wait\": b\nstep \"Done\": c").diagram
        guard diagram.steps.count == 3 else {
            check(false, "the stations fixture parses")
            return
        }
        diagram.steps[1].title = ""
        let scene = FlowScene(diagram: diagram)
        let originalFrame = web.frame
        web.setFrameSize(NSSize(width: 720 + 2 * DiagramTemplate.flowBleed, height: scene.displayHeight(forWidth: 720)))
        defer { web.frame = originalFrame }
        web.loadHTMLString(DiagramTemplate.flowDocument(scene), baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("document.querySelector('.dot .title')?.textContent === 'Ask'") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let result = try? await web.evaluateJavaScript("""
            (() => {
              const titles = [...document.querySelectorAll('.dot .title')].map(s => s.textContent);
              const ring = parseFloat(getComputedStyle(document.querySelector('.dot span')).outlineOffset) + 2;
              const span = [...document.querySelectorAll('.dot span')].find(s => s.getClientRects().length);
              // Space on a focused station presses it; anywhere else it plays or pauses.
              const space = target => !target.dispatchEvent(new KeyboardEvent('keydown', { key: ' ', bubbles: true, cancelable: true }));
              const playing = () => document.getElementById('play').getAttribute('aria-label') === 'Pause';
              const onStation = [space(document.querySelector('.dot')), playing()];
              const onBody = [space(document.body), playing()];
              space(document.body);
              return { titles: titles.join('|'), inside: span.getBoundingClientRect().left - ring >= 0,
                       space: [...onStation, ...onBody, playing()].join(' ') };
            })()
            """) as? [String: Any]
        check(result?["titles"] as? String == "Ask|2|Done", "a step without a title shows its number, got \(String(describing: result?["titles"]))")
        check(result?["inside"] as? Bool == true, "the first station's focus ring stays inside the figure")
        check(result?["space"] as? String == "false false true true false",
              "Space on a station is left to the button, and elsewhere toggles play, got \(String(describing: result?["space"]))")
    }

    /// Verifies mark layers draw, morph/change across steps, survive rapid seeks, play with Reduce Motion on,
    /// and never interpret untrusted text as markup.
    private static func checkFlowMarks(web: WKWebView, check: (Bool, String) -> Void) async {
        let source = """
            plot pie
            unit h
            sleep: Sleep = 8
            study: Study = 4
            other: "<img src=x onerror=alert(1)>" = 12
            step "Baseline": A regular day.
            step "Shift": Study doubles.
              set sleep = 6
              set study = 8
              set other = 10
              mark study: accent
              tag study: doubled
            step "Hide": Hide other.
              hide other
            """
        guard let scene = try? FlowScene(source: source) else {
            check(false, "the marks fixture parses")
            return
        }
        let originalFrame = web.frame
        web.setFrameSize(NSSize(width: 720, height: scene.displayHeight(forWidth: 720)))
        defer { web.frame = originalFrame }
        for reduced in [false, true] {
            let setup = "window.flowReduced = \(reduced); window.matchMedia = () => ({ matches: \(reduced) });\n" + flowClock
            let html = DiagramTemplate.flowDocument(scene).replacingOccurrences(of: "<script>", with: "<script>" + setup)
            web.loadHTMLString(html, baseURL: nil)
            for _ in 0..<100 {
                if (try? await web.evaluateJavaScript("window.flowReduced === \(reduced) && !!window.flotion && document.querySelectorAll('.m-area').length === 3") as? Bool) == true { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            let result = try? await web.evaluateJavaScript("""
                (() => {
                  const areas = [...document.querySelectorAll('.m-area')];
                  const titles = [...document.querySelectorAll('.m-title')];
                  const notes = [...document.querySelectorAll('.m-note')];
                  const safeText = !document.querySelector('img') &&
                    titles[2].querySelector('text').textContent.includes('<img src=x');
                  const d0 = areas[1].querySelector('path').getAttribute('d');
                  const drawn = areas.length === 3 && titles.length === 3 && !!d0;

                  // Advance to step 1 and check the morph.
                  window.flotion.go(1);
                  const d1Immediate = areas[1].querySelector('path').getAttribute('d');
                  const changedImmediately = d1Immediate !== d0;
                  // Every slice stays on the circle at every moment of the change. Finished paths are rounded to 0.1 pt.
                  const onCircle = d => {
                    const [cx, cy, x1, y1, r, , , , , x2, y2] = d.split(/[^-.0-9]+/).filter(Boolean).map(Number);
                    return Math.abs(Math.hypot(x1 - cx, y1 - cy) - r) < .1 && Math.abs(Math.hypot(x2 - cx, y2 - cy) - r) < .1;
                  };
                  let round = true, between = 0;
                  for (let i = 0; i < 30; i++) {
                    window.flowClock.step();
                    const ds = areas.map(a => a.querySelector('path').getAttribute('d'));
                    round &&= ds.every(onCircle);
                    if (ds[1] !== d0) between++;
                  }
                  round &&= between > 15;
                  const d1 = areas[1].querySelector('path').getAttribute('d');
                  const step1OK = d1 !== d0 &&
                    areas[1].dataset.tone === 'accent' &&
                    titles[1].querySelector('text').textContent === 'Study 8 h' &&
                    notes[1].querySelector('text').textContent === 'doubled';

                  // Rapid seek back and forth should detach prior ghosts immediately and settle on step 2.
                  window.flotion.go(2);
                  window.flowClock.step();
                  window.flotion.go(0);
                  const priorGhosts = [...document.querySelectorAll('.ghost')];
                  window.flowClock.step();
                  window.flotion.go(2);
                  const priorCleared = priorGhosts.every(g => !g.isConnected);
                  for (let i = 0; i < 30; i++) window.flowClock.step();
                  document.getAnimations().forEach(a => a.finish());
                  const runningGhosts = [...document.querySelectorAll('.ghost')]
                    .filter(g => g.getAnimations().some(a => a.playState === 'running')).length;
                  const rapidOK = priorCleared && runningGhosts === 0 &&
                    areas[2].classList.contains('off') &&
                    !areas[0].classList.contains('off') &&
                    !areas[1].classList.contains('off');
                  return { drawn, safeText, round, changedImmediately, step1OK, rapidOK, priorCleared, runningGhosts };
                })()
                """) as? [String: Any]
            let suffix = reduced ? " (with Reduce Motion)" : ""
            check(result?["drawn"] as? Bool == true && result?["safeText"] as? Bool == true,
                  "marks draw and treat untrusted labels as plain text" + suffix)
            check(result?["step1OK"] as? Bool == true,
                  "marks update path, tone, text and tag between steps" + suffix)
            check(result?["rapidOK"] as? Bool == true,
                  "marks survive a rapid seek without lingering ghost paths" + suffix + ", got \(String(describing: result))")
            check(result?["round"] as? Bool == true, "pie slices stay on their circle while they change" + suffix)
            check(result?["changedImmediately"] as? Bool == false,
                  "marks move to the target path instead of jumping" + suffix)
        }
    }

    /// A figure without steps has no step text, so VoiceOver reads the nodes on show.
    private static func checkFlowStillLabel(web: WKWebView, check: (Bool, String) -> Void) async {
        guard let scene = try? FlowScene(source: "a: Client\nb: API\nc: Redis\na -> b -> c") else {
            check(false, "the still-figure fixture parses")
            return
        }
        web.loadHTMLString(DiagramTemplate.flowDocument(scene), baseURL: nil)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!window.flotion && document.getElementById('scene').textContent.includes('Redis')") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let label = try? await web.evaluateJavaScript("document.getElementById('stage').getAttribute('aria-label')") as? String
        check(label == "Figure: Client, API, Redis", "a figure without steps is labelled by its nodes, got \(String(describing: label))")
    }

    static func run(model: AppModel, output: URL) async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var failures: [String] = []
        var log: [String] = []

        func check(_ condition: Bool, _ what: String) {
            log.append((condition ? "ok   " : "FAIL ") + what)
            if !condition { failures.append(what) }
        }
        /// Some behaviour only happens when the app has keyboard focus (SwiftUI key handlers, for one).
        /// A run in the background never takes focus, so such checks are skipped and listed, never
        /// passed silently. Wrap them as `if needsFocus("what is checked") { ... }`.
        func needsFocus(_ what: String) -> Bool {
            if NSApp.isActive { return true }
            log.append("skip \(what): needs keyboard focus; run FLOTION_FOREGROUND=1 Scripts/selftest.sh")
            return false
        }
        func pause(_ ms: Int = 120) async { try? await Task.sleep(for: .milliseconds(ms)) }
        /// Waits for a condition instead of guessing a delay, so the test is not timing-sensitive.
        func waitFor(_ seconds: Double = 5, _ condition: () -> Bool) async {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        }
        func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil } }
        func responder() -> BlockTextView? { window()?.firstResponder as? BlockTextView }
        func findView<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
            guard let view else { return nil }
            if let match = view as? T { return match }
            for sub in view.subviews { if let found = findView(type, in: sub) { return found } }
            return nil
        }
        func findController() -> EditorController? {
            findView(EditorTableView.self, in: window()?.contentView)?.delegate as? EditorController
        }
        func type(_ text: String) {
            guard let tv = responder() else { failures.append("no focused text view when typing '\(text)'"); return }
            tv.insertText(text, replacementRange: tv.selectedRange())
        }
        func key(_ selector: Selector) { responder()?.doCommand(by: selector) }
        func pressDiagramKey(_ character: String, code: UInt16, in table: EditorTableView) {
            guard let w = table.window,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: w.windowNumber, context: nil, characters: character,
                                               charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) else { return }
            table.keyDown(with: event)
        }
        func snapshot(_ name: String, view explicitView: NSView? = nil, in folder: URL? = nil) {
            guard let view = explicitView ?? window()?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                failures.append("no window to snapshot for \(name)")
                return
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: (folder ?? output).appendingPathComponent("\(name).png"))
        }
        let newline = #selector(NSResponder.insertNewline(_:))

        await waitFor { model.editor != nil && window() != nil }
        await pause(300)
        snapshot("01-launch")
        check(model.title == "Getting started", "first launch opens the welcome page")
        check((model.editor?.blocks.count ?? 0) == 10, "welcome page has its 10 blocks")
        let welcomeID = model.selectedPageID

        await model.newPage()
        await pause(400)
        check(responder()?.isTitle == true, "a new page puts the caret in the title")
        type("Smoke test")
        await pause()
        check(model.title == "Smoke test", "typing in the title renames the page")
        check(model.pages.contains { $0.title == "Smoke test" }, "the sidebar sees the new title")

        key(newline)
        check(responder().map { !$0.isTitle } == true, "Return in the title moves to the first block")
        type("# "); type("Heading one")
        key(newline)
        type("Plain paragraph with bold word")
        if let tv = responder() {
            tv.setSelectedRange(NSRange(location: 21, length: 4))
            tv.toggleBold(nil)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        }
        key(newline)
        type("- "); type("first item")
        key(newline)
        type("second item")
        key(#selector(NSResponder.insertTab(_:)))
        key(newline); key(newline); key(newline)
        type("[] "); type("a task")
        key(newline); key(newline)
        type("---")
        // The empty block shows its hint, and plain typing (no Markdown shortcut, so no
        // row refresh) must repaint the view so the hint does not stay under the text.
        await pause()
        check(responder()?.drewPlaceholder == true, "an empty focused block shows its placeholder")
        type("Last line")
        await pause()
        check(responder()?.drewPlaceholder == false, "typing into an empty block clears its placeholder")
        await pause()

        let blocks = model.editor?.blocks ?? []
        check(blocks.map(\.type) == [.heading1, .paragraph, .bullet, .bullet, .todo, .divider, .paragraph],
              "typed blocks have the expected types, got \(blocks.map(\.type.rawValue))")
        check(blocks.map(\.plainText) == ["Heading one", "Plain paragraph with bold word", "first item", "second item", "a task", "", "Last line"],
              "typed blocks have the expected text, got \(blocks.map(\.plainText))")
        check(blocks.count > 3 && blocks[3].depth == 1, "Tab indents the second list item")
        check(blocks.count > 1 && blocks[1].runs.contains { $0.text == "bold" && $0.marks.contains(.bold) }, "Cmd-B makes the selection bold")
        check(responder()?.string == "Last line", "the caret ends in the last block")
        snapshot("02-edited")

        // Backspace at the start of a block merges it into the one above; undo brings it back.
        if blocks.count == 7, let tv = responder() {
            model.editor?.focus = nil
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            key(#selector(NSResponder.deleteBackward(_:)))
            check(model.editor?.blocks.count == 6, "Backspace at the start removes the divider above")
            model.editor?.undo()
            check(model.editor?.blocks.count == 7, "Undo restores it")
        }

        await pause(700) // let the debounced save land
        if let workspace = model.workspace, let pageID = model.selectedPageID {
            let saved = (try? workspace.blocks(pageID: pageID)) ?? []
            let current = model.editor?.blocks ?? []
            check(saved.map(\.id) == current.map(\.id) && saved.map(\.runs) == current.map(\.runs) && saved.map(\.type) == current.map(\.type),
                  "the database matches the editor after the autosave delay")
            check((try? workspace.page(id: pageID))?.title == "Smoke test", "the title is saved")

            // A write from another process (as flotion-mcp makes) appears without reloading.
            _ = try? workspace.insertBlocks(pageID: pageID, MarkdownCodec.parse("Added from outside the editor."),
                                            context: ChangeContext(actor: "selftest"))
            await waitFor { model.editor?.blocks.last?.plainText == "Added from outside the editor." }
            check(model.editor?.blocks.last?.plainText == "Added from outside the editor.", "an external write shows up live in the open page")
            snapshot("03-live-refresh")

            // Below the last block there is room to scroll it up and click to keep typing.
            if let table = findView(EditorTableView.self, in: window()?.contentView),
               let controller = table.delegate as? EditorController, let scroll = table.enclosingScrollView {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, table.frame.height - scroll.contentView.bounds.height)))
                scroll.reflectScrolledClipView(scroll.contentView)
                window()?.displayIfNeeded()
                let lastBlock = table.rect(ofRow: controller.endRow - 1)
                let gap = scroll.contentView.bounds.maxY - lastBlock.maxY
                check(gap >= Theme.minimumEndSpace - 1, "scrolled to the end, the last block sits \(Int(gap)) pt above the bottom edge")
                let count = model.editor?.blocks.count ?? 0
                if let end = table.view(atColumn: 0, row: controller.endRow, makeIfNecessary: false) as? EndSpaceCell,
                   let event = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window()?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    end.mouseDown(with: event)
                    end.mouseDown(with: event)
                    await pause()
                    check(model.editor?.blocks.count == count + 1 && model.editor?.blocks.last?.type == .paragraph
                          && model.editor?.blocks.last?.runs.isEmpty == true,
                          "clicking below the last block adds one empty block, however often it is clicked")
                    check(responder()?.blockID == model.editor?.blocks.last?.id, "the caret goes to that empty block")
                    type("Typed at the end")
                    check(model.editor?.blocks.last?.plainText == "Typed at the end", "typing there fills the new block")
                    snapshot("03b-end-space")
                    // Let it save before the next external write appends after it.
                    await waitFor { model.editor?.hasPendingChanges == false }
                    await pause(100)
                } else {
                    check(false, "the space after the last block is a row of the table")
                }
            }
        }

        // A diagram created the way the MCP tool creates one renders in the sandboxed web view.
        if let workspace = model.workspace, let pageID = model.selectedPageID {
            let source = """
                flow right
                client: Client
                server: Server
                client -> server
                step "SYN": The client asks to open a connection.
                  send client -> server: SYN
                  tag client: SYN sent
                  tag server: listening
                step "SYN-ACK": The server acknowledges and asks back.
                  send server -> client: SYN-ACK
                  tag server: SYN received
                step "ACK": The client confirms. The connection is open.
                  send client -> server: ACK
                  tag client, server: established
                  mark client, server: good
                """
            let created = try? workspace.createDiagram(pageID: pageID, title: "TCP three-way handshake", format: .flow, source: source,
                                                       context: ChangeContext(actor: "selftest"))
            check(created != nil, "a Flow diagram passes validation and is stored")
            await waitFor { model.editor?.blocks.last?.type == .diagram }
            await pause(1200) // the web view loads asynchronously
            check(model.editor?.blocks.last?.type == .diagram, "the diagram block appears in the open page")

            func findWebView(_ view: NSView?) -> WKWebView? {
                guard let view else { return nil }
                if let web = view as? WKWebView { return web }
                for sub in view.subviews { if let found = findWebView(sub) { return found } }
                return nil
            }
            if let web = findWebView(window()?.contentView) {
                // The document loads in its own process: wait for the player instead of guessing how long that takes.
                for _ in 0..<100 {
                    if (try? await web.evaluateJavaScript("!!window.flotion") as? Bool) == true { break }
                    await pause(50)
                }
                let count = try? await web.evaluateJavaScript("window.flotion ? window.flotion.count : -1") as? Int
                check(count == 3, "the player loaded with 3 steps, got \(String(describing: count))")
                let drawn = try? await web.evaluateJavaScript("document.querySelectorAll('.node').length * 10 + document.querySelectorAll('.edge').length") as? Int
                check(drawn == 21, "the player drew 2 nodes and 1 edge, got \(String(describing: drawn))")
                let fits = try? await web.evaluateJavaScript("document.documentElement.scrollHeight <= window.innerHeight + 1") as? Bool
                check(fits == true, "the diagram block is exactly as tall as its drawing, caption and controls")
                let fetchResult = try? await web.callAsyncJavaScript(
                    "try { await fetch('https://example.com/'); return 'loaded' } catch (e) { return 'blocked' }",
                    arguments: [:], in: nil, contentWorld: .page) as? String
                check(fetchResult == "blocked", "fetch() from a diagram is blocked, got \(String(describing: fetchResult))")
                let imageResult = try? await web.callAsyncJavaScript(
                    "return await new Promise(r => { const i = new Image(); i.onload = () => r('loaded'); i.onerror = () => r('blocked'); i.src = 'https://example.com/a.png'; setTimeout(() => r('timeout'), 4000) })",
                    arguments: [:], in: nil, contentWorld: .page) as? String
                check(imageResult == "blocked", "a remote image in a diagram is blocked, got \(String(describing: imageResult))")
                func webSnapshot(_ name: String) async {
                    guard let image = try? await web.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation,
                          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
                    try? png.write(to: output.appendingPathComponent("\(name).png"))
                }
                await webSnapshot("05-diagram-step1")
                let sequence = try? await web.evaluateJavaScript("""
                    (() => {
                      const next = document.getElementById('next');
                      const prev = document.getElementById('prev');
                      const title = document.getElementById('cap-title');
                      const seen = [];
                      for (const button of [next, next, prev, prev, next, next]) {
                        button.click();
                        seen.push(window.flotion.index() + ':' + title.textContent);
                      }
                      const caption = document.getElementById('caption');
                      const outgoing = document.querySelectorAll('.cap-copy[aria-hidden="true"]');
                      const animated = caption.getAnimations().length > 0;
                      return { sequence: seen.join('|'), motion:
                        animated && outgoing.length > 0 && [...outgoing].every(copy => !copy.querySelector('[id]')) };
                    })()
                    """) as? [String: Any]
                let captions = sequence?["sequence"] as? String
                check(captions == "1:SYN-ACK|2:ACK|1:SYN-ACK|0:SYN|1:SYN-ACK|2:ACK",
                      "rapid diagram clicks update the step and caption together, got \(String(describing: captions))")
                check(sequence?["motion"] as? Bool == true, "caption motion stays animated and keeps outgoing text out of accessibility")
                // Wait for the last journey and caption to finish instead of guessing how long a busy Mac needs.
                for _ in 0..<60 {
                    await pause(50)
                    if (try? await web.evaluateJavaScript("!document.querySelector('.token') && document.querySelectorAll('.cap-copy').length === 1") as? Bool) == true { break }
                }
                let settled = try? await web.evaluateJavaScript("document.querySelectorAll('.cap-copy').length === 1") as? Bool
                check(settled == true, "interrupted caption animations clean up after settling")
                let last = try? await web.evaluateJavaScript("[...document.querySelectorAll('.node')].map(n => n.dataset.tone + ':' + n.querySelector('.tag').textContent).join(' ')") as? String
                check(last == "good:established good:established", "step 3 shows both ends established, got \(String(describing: last))")
                let head = try? await web.evaluateJavaScript("document.querySelector('.edge').classList.contains('at-hi')") as? Bool
                check(head == true, "the arrowhead is at the server end on the final ACK")
                await webSnapshot("06-diagram-step3")
                _ = try? await web.evaluateJavaScript("document.getElementById('prev').click()")
                await pause(360)
                await webSnapshot("06a-diagram-reply-travel")
                let journey = try? await web.callAsyncJavaScript("""
                    const receiver = document.querySelectorAll('.node')[0];
                    const tag = () => receiver.querySelector('.tag').textContent;
                    const pending = tag() === 'established';
                    const samples = [];
                    const deadline = performance.now() + 3000;
                    while (performance.now() < deadline) {
                      await new Promise(requestAnimationFrame);
                      const dot = document.querySelector('.token');
                      if (!dot) break;
                      if (+dot.getAttribute('opacity') > .5) {
                        samples.push({ x: +dot.getAttribute('cx'), pending: tag() === 'established',
                          trail: +document.querySelector('.message-trail').getAttribute('stroke-dasharray').split(' ')[0] > 0 });
                      }
                    }
                    return { pending, samples: samples.length,
                      movedBack: samples.length > 1 && samples[0].x > samples[samples.length - 1].x,
                      stayedPending: samples.every(s => s.pending), trail: samples.some(s => s.trail),
                      arrived: tag() === 'SYN sent', cleaned: !document.querySelector('.message-trail'),
                      pulse: receiver.querySelector('.ring').getAnimations().some(a => a.playState === 'running') &&
                        receiver.querySelector('.inner').getAnimations().some(a => a.playState === 'running') };
                    """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
                check(journey?["pending"] as? Bool == true && journey?["stayedPending"] as? Bool == true,
                          "a receiver keeps its previous status while the message is traveling")
                check(journey?["movedBack"] as? Bool == true && journey?["trail"] as? Bool == true,
                          "the reply visibly travels backward along the arrow with a tapering trail")
                check(journey?["arrived"] as? Bool == true && journey?["pulse"] as? Bool == true && journey?["cleaned"] as? Bool == true,
                          "arrival reveals the receiving status, pulses and bumps the receiver and removes the travel graphics")
                // Interrupt a reply, jump with a dot, then go back with the keyboard. Only the
                // latest destination may commit a delayed receiver update.
                _ = try? await web.evaluateJavaScript("document.getElementById('next').click()")
                await pause(300)
                _ = try? await web.evaluateJavaScript("""
                    document.querySelectorAll('.dot')[0].click();
                    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight' }));
                    """)
                await pause(1000)
                let interrupted = try? await web.evaluateJavaScript("""
                    window.flotion.index() === 1 && document.getElementById('cap-title').textContent === 'SYN-ACK' &&
                    [...document.querySelectorAll('.node .tag')].map(n => n.textContent).join('|') === 'SYN sent|SYN received' &&
                    [...document.querySelectorAll('.node')].every(n => !n.dataset.tone) &&
                    !document.querySelector('.token, .message-trail')
                    """) as? Bool
                check(interrupted == true, "interrupting a journey via arrows, dots and keyboard cannot apply a stale arrival")
                _ = try? await web.evaluateJavaScript("window.flotion.go(2)")
                await pause(1000)
                if let scroll = web.enclosingScrollView, let table = scroll.documentView as? EditorTableView,
                   let controller = table.editor, let editor = model.editor,
                   let diagram = editor.blocks.last, let w = table.window {
                    let row = editor.blocks.count
                    let previous = table.view(atColumn: 0, row: row - 1, makeIfNecessary: true) as? TextBlockCell
                    let webPoint = table.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), from: web)
                    let hit = table.hitTest(table.convert(webPoint, to: table.superview))
                    check(hit === web || hit?.isDescendant(of: web) == true, "the interactive diagram receives clicks inside the player")
                    let clip = scroll.contentView
                    let original = clip.bounds.origin
                    clip.scroll(to: NSPoint(x: 0, y: table.frame.height - clip.bounds.height))
                    scroll.reflectScrolledClipView(clip)
                    w.displayIfNeeded()
                    let bottom = clip.bounds.minY
                    if web.visibleRect.contains(NSPoint(x: web.bounds.midX, y: web.bounds.midY)),
                       let wheel = TestHost.wheelEvent(over: web, deltaY: 40) {
                        // Dequeue the event so AppKit exposes it as the current event during hit-testing.
                        NSApp.postEvent(wheel, atStart: true)
                        if let queuedWheel = NSApp.nextEvent(matching: .scrollWheel, until: .distantPast, inMode: .default, dequeue: true) {
                            let wheelPoint = table.convert(queuedWheel.locationInWindow, from: nil)
                            check(table.hitTest(table.convert(wheelPoint, to: table.superview)) === table,
                                  "a wheel event over the interactive diagram targets the editor directly")
                            w.sendEvent(queuedWheel)
                        }
                        await waitFor(1) { clip.bounds.minY < bottom }
                        check(clip.bounds.minY < bottom, "a wheel turn over the interactive diagram scrolls the page")
                    } else {
                        check(false, "the interactive diagram is visible for the wheel test")
                    }
                    let top = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -table.bounds.height)).minY
                    clip.setBoundsOrigin(NSPoint(x: original.x, y: top - 40))
                    check(abs(clip.bounds.minY - top) <= 0.5, "the editor clamps a scroll step past the top of the page")
                    clip.setBoundsOrigin(NSPoint(x: original.x, y: bottom + 40))
                    check(abs(clip.bounds.minY - bottom) <= 0.5, "the editor clamps a scroll step past the bottom of the page")
                    clip.scroll(to: original)
                    scroll.reflectScrolledClipView(clip)
                    if let click = NSEvent.mouseEvent(with: .leftMouseDown, location: table.convert(webPoint, to: nil),
                                                       modifierFlags: [.command, .shift], timestamp: 0, windowNumber: w.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        table.mouseDown(with: click)
                    }
                    check(controller.selectedDiagramID == diagram.id, "a Command–Shift click selects the interactive diagram even when the table receives it")
                    if let tv = previous?.blockTextView {
                        w.makeFirstResponder(tv)
                        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                        key(#selector(NSResponder.moveDown(_:)))
                    }
                    check(controller.selectedDiagramID == diagram.id && w.firstResponder === table,
                          "Down from text selects the whole diagram")
                    pressDiagramKey("\u{1B}", code: 53, in: table)
                    check(controller.selectedDiagramID == nil && responder() === previous?.blockTextView,
                          "Escape clears the diagram selection and returns to text")
                } else {
                    check(false, "the player is hosted in the editor table")
                }
                await checkFlowSequence(web: web, output: output, check: check)
                await checkFlowEdgeTypes(web: web, check: check)
                await checkFlowTypedJourneys(web: web, check: check)
                await checkFlowStations(web: web, check: check)
                await checkFlowStillLabel(web: web, check: check)
                await checkFlowMarks(web: web, check: check)
                if let scene = try? FlowScene(source: source) {
                    let doc = DiagramTemplate.flowDocument(scene).replacingOccurrences(of: "<script>", with: "<script>window.__selftestScrollStep=1;")
                    web.loadHTMLString(doc, baseURL: nil)
                    for _ in 0..<100 {
                        if (try? await web.evaluateJavaScript("window.__selftestScrollStep === 1 && !!window.flotion && !!window.flotion.point") as? Bool) == true { break }
                        await pause(30)
                    }
                    // Scroll clears hover-only lighting on a stepped figure via real cell tracking events, while keeping a kept part.
                    if let scroll = web.enclosingScrollView, let firstKey = scene.lens?.parts.first?.key,
                       let stepCell = web.superview?.superview as? DiagramBlockCell,
                       let w = scroll.window,
                       let enterEvent = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                               timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                                               eventNumber: 0, trackingNumber: 0, userData: nil),
                       let exitEvent = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
                                                              timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                                              eventNumber: 0, trackingNumber: 0, userData: nil) {
                        let clip = scroll.contentView
                        let saved = clip.bounds.origin
                        let scrolled = NSPoint(x: saved.x, y: saved.y >= 60 ? saved.y - 60 : saved.y + 60)
                        let untouchedBefore = stepCell.scrollNoticeCount
                        clip.scroll(to: scrolled)
                        scroll.reflectScrolledClipView(clip)
                        check(stepCell.scrollNoticeCount == untouchedBefore, "scrolling past an untouched stepped figure sends no scroll notice")
                        clip.scroll(to: saved)
                        scroll.reflectScrolledClipView(clip)

                        stepCell.mouseEntered(with: enterEvent)
                        let pointed = try? await web.evaluateJavaScript("""
                            (() => { window.flotion.point('\(firstKey)'); return window.flotion.state().kind; })()
                            """) as? String
                        check(pointed == "pointing", "stepped figure enters pointing state before scroll, got \(String(describing: pointed))")
                        clip.scroll(to: scrolled)
                        scroll.reflectScrolledClipView(clip)
                        await pause(120)
                        let afterScroll = try? await web.evaluateJavaScript("window.flotion.state().kind + ':' + document.getElementById('stage').hasAttribute('data-lens-on')") as? String
                        check(afterScroll == "rest:false", "scrolling the note lets go of a pointed part on a stepped figure, got \(String(describing: afterScroll))")
                        let kept = try? await web.evaluateJavaScript("(() => { window.flotion.pick('\(firstKey)'); return window.flotion.state().kind; })()") as? String
                        check(kept == "kept", "picking a part keeps it on a stepped figure")
                        clip.scroll(to: saved)
                        scroll.reflectScrolledClipView(clip)
                        await pause(120)
                        let keptAfterScroll = try? await web.evaluateJavaScript("window.flotion.state().kind + ':' + document.getElementById('stage').hasAttribute('data-lens-on')") as? String
                        check(keptAfterScroll == "kept:true", "scrolling the note keeps a kept part on a stepped figure, got \(String(describing: keptAfterScroll))")
                        _ = try? await web.evaluateJavaScript("window.flotion.release()")
                        // Exit right before a scroll still clears once, then stays quiet.
                        stepCell.mouseExited(with: exitEvent)
                        let beforeExitScroll = stepCell.scrollNoticeCount
                        clip.scroll(to: scrolled)
                        scroll.reflectScrolledClipView(clip)
                        let afterFirstExitScroll = stepCell.scrollNoticeCount
                        clip.scroll(to: saved)
                        scroll.reflectScrolledClipView(clip)
                        check(afterFirstExitScroll == beforeExitScroll + 1 && stepCell.scrollNoticeCount == afterFirstExitScroll,
                              "a scroll right after mouseExited notifies once then stays quiet")
                    }
                    // Real NSEvent mouse click + key checks (fails on 6fbb09c where mouse click focuses the part).
                    if let w = web.window, let table = web.enclosingScrollView?.documentView as? EditorTableView,
                       let editor = model.editor, let prevCell = table.view(atColumn: 0, row: editor.blocks.count - 1, makeIfNecessary: true) as? TextBlockCell {
                        func clickStagePart(_ key: String, in targetWeb: WKWebView) async -> (activeTag: String, activeKey: String, focusVisible: Bool)? {
                            guard let pt = try? await targetWeb.evaluateJavaScript("""
                                (() => {
                                  const el = document.querySelector('.lens-hit[data-k="\(key)"]');
                                  if (!el) return null;
                                  const r = el.getBoundingClientRect();
                                  return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
                                })()
                                """) as? [String: Double],
                                  let px = pt["x"], let py = pt["y"] else { return nil }
                            // WKWebView is flipped; convert CSS viewport coords to window coords.
                            let local = NSPoint(x: px, y: targetWeb.isFlipped ? py : targetWeb.bounds.height - py)
                            let winPt = targetWeb.convert(local, to: nil)
                            if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: winPt, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                               let up = NSEvent.mouseEvent(with: .leftMouseUp, location: winPt, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) {
                                w.makeFirstResponder(targetWeb)
                                w.sendEvent(down)
                                w.sendEvent(up)
                            }
                            await pause(80)
                            guard let info = try? await targetWeb.evaluateJavaScript("""
                                (() => {
                                  const a = document.activeElement;
                                  return {
                                    tag: a ? a.tagName : 'none',
                                    key: a?.getAttribute?.('data-k') || a?.id || '',
                                    fv: !!(a && a.matches && a.matches(':focus-visible')),
                                  };
                                })()
                                """) as? [String: Any] else { return nil }
                            return (info["tag"] as? String ?? "", info["key"] as? String ?? "", info["fv"] as? Bool ?? false)
                        }
                        func sendWebKey(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], to targetWeb: WKWebView) async {
                            if let kd = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code),
                               let ku = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                                w.makeFirstResponder(targetWeb)
                                w.sendEvent(kd)
                                w.sendEvent(ku)
                            }
                            await pause(80)
                        }
                        _ = try? await web.evaluateJavaScript("window.flotion.go(0); window.flotion.release();")
                        if let hitInfo = await clickStagePart("n:client", in: web) {
                            let keptState = try? await web.evaluateJavaScript("window.flotion.state().kind") as? String
                            check(keptState == "kept", "real mouse click on stepped part keeps it, got \(String(describing: keptState))")
                            check(hitInfo.activeKey != "n:client", "real mouse click does not leave focus on part (active=\(hitInfo.activeTag):\(hitInfo.activeKey), focusVisible=\(hitInfo.focusVisible))")
                            await sendWebKey(String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124, to: web)
                            let afterRight = try? await web.evaluateJavaScript("window.flotion.index() + ':' + window.flotion.state().kind") as? String
                            check(afterRight == "1:rest", "ArrowRight after real mouse click advances step, got \(String(describing: afterRight))")
                            await sendWebKey(String(UnicodeScalar(NSLeftArrowFunctionKey)!), code: 123, to: web)
                            let afterLeft = try? await web.evaluateJavaScript("window.flotion.index()") as? Int
                            check(afterLeft == 0, "ArrowLeft after real mouse click goes back, got \(String(describing: afterLeft))")
                            await sendWebKey(" ", code: 49, to: web)
                            let afterSpace = try? await web.evaluateJavaScript("window.flotion.state().kind") as? String
                            check(afterSpace == "playing", "Space after real mouse click starts play, got \(String(describing: afterSpace))")
                            await sendWebKey(" ", code: 49, to: web)
                            // Click after Tab/focus had already landed on a part.
                            _ = try? await web.evaluateJavaScript("document.querySelector('.lens-hit[data-k=\"n:server\"]')?.focus();")
                            if let afterTabClick = await clickStagePart("n:client", in: web) {
                                check(afterTabClick.activeKey != "n:client" && afterTabClick.activeKey != "n:server",
                                      "real mouse click after keyboard focus moves focus off part (active=\(afterTabClick.activeTag):\(afterTabClick.activeKey))")
                                await sendWebKey(String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124, to: web)
                                let idxAfter = try? await web.evaluateJavaScript("window.flotion.index()") as? Int
                                check(idxAfter == 1, "ArrowRight advances step when clicked after keyboard focus, got \(String(describing: idxAfter))")
                            }
                            // Tab after a click lands on a sensible active part.
                            _ = try? await web.evaluateJavaScript("window.flotion.go(0);")
                            _ = await clickStagePart("n:client", in: web)
                            if needsFocus("Tab after a click moves focus to the clicked part") {
                                await sendWebKey("\t", code: 48, to: web)
                                let tabKey = try? await web.evaluateJavaScript("document.activeElement?.getAttribute?.('data-k') || ''") as? String
                                check(tabKey == "n:client", "Tab after clicking client lands on client, got \(String(describing: tabKey))")
                            }
                            // Esc after a click lets go.
                            _ = await clickStagePart("n:client", in: web)
                            await sendWebKey("\u{1B}", code: 53, to: web)
                            let afterEsc = try? await web.evaluateJavaScript("window.flotion.state().kind") as? String
                            check(afterEsc == "rest", "Esc after real mouse click lets go on stepped figure, got \(String(describing: afterEsc))")
                        } else {
                            check(false, "could locate stepped part for real NSEvent click check")
                        }
                        // Clicking back into note text: typing, Cmd-C, Delete and arrow keys work and are not swallowed.
                        let tv = prevCell.blockTextView
                        let originalNote = tv.string
                        w.makeFirstResponder(tv)
                        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                        type("!")
                        check(tv.string == originalNote + "!", "typing in the note works after clicking the figure")
                        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length - 1, length: 1))
                        key(#selector(NSText.copy(_:)))
                        check(NSPasteboard.general.string(forType: .string) == "!", "Cmd-C in the note copies text after clicking the figure")
                        key(#selector(NSResponder.moveLeft(_:)))
                        key(#selector(NSResponder.moveRight(_:)))
                        check(tv.selectedRange().location == (tv.string as NSString).length, "arrow keys move caret in the note after clicking the figure")
                        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                        key(#selector(NSResponder.deleteBackward(_:)))
                        check(tv.string == originalNote, "Delete edits the note after clicking the figure")
                        // Order (d): Esc while the web view is NOT first responder goes to the note, not the figure.
                        _ = try? await web.evaluateJavaScript("window.flotion.go(0); window.flotion.pick('n:client');")
                        w.makeFirstResponder(tv)
                        if let kd = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53),
                           let ku = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                            w.sendEvent(kd)
                            w.sendEvent(ku)
                        }
                        await pause(80)
                        let afterNonResponderEsc = try? await web.evaluateJavaScript("window.flotion.state().kind") as? String
                        print("ESC-ORDER (d) webView not firstResponder: state after Esc = \(String(describing: afterNonResponderEsc))")
                        _ = try? await web.evaluateJavaScript("window.flotion.release();")
                    }
                }
            } else {
                check(false, "a web view exists for the visible diagram block")
            }
            snapshot("07-page-with-diagram")

            let drawing = try? workspace.createDiagram(pageID: pageID, title: "Static flow", format: .flow, source: """
                flow right
                first: Draft
                next: Review
                first -> next
                """,
                context: ChangeContext(actor: "selftest"))
            if let (_, block) = drawing, let w = window() {
                await waitFor { model.editor?.blocks.last?.id == block.id }
                if let editor = model.editor, let table = findWebView(w.contentView)?.enclosingScrollView?.documentView as? EditorTableView,
                   let controller = table.editor, let i = editor.index(of: block.id) {
                    let row = i + 1
                    table.scrollRowToVisible(row)
                    table.layoutSubtreeIfNeeded()
                    let rect = table.rect(ofRow: row)
                    let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? DiagramBlockCell
                    // Drawing clicks belong to the still figure's lens now; the caption selects the block.
                    await waitFor { cell?.webView != nil }
                    cell?.layoutSubtreeIfNeeded()
                    if let staticWeb = cell?.webView {
                        for _ in 0..<100 {
                            if (try? await staticWeb.evaluateJavaScript("!!window.flotion && !!window.flotion.point") as? Bool) == true { break }
                            await pause(30)
                        }
                        let drawingPoint = table.convert(NSPoint(x: staticWeb.bounds.midX, y: staticWeb.bounds.midY), from: staticWeb)
                        // Dequeue a mouse-down so NSApp.currentEvent is not a stale scrollWheel from earlier in the test.
                        if let click = NSEvent.mouseEvent(with: .leftMouseDown, location: table.convert(drawingPoint, to: nil),
                                                          modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                            NSApp.postEvent(click, atStart: true)
                            _ = NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast, inMode: .default, dequeue: true)
                        }
                        let drawingHit = table.hitTest(table.convert(drawingPoint, to: table.superview))
                        check(drawingHit === staticWeb || drawingHit?.isDescendant(of: staticWeb) == true,
                              "a click on a still figure's drawing reaches the player, got \(String(describing: drawingHit))")
                        // Scroll clears hover-only lighting on a still figure via real cell tracking events, while keeping a kept part.
                        if let scroll = staticWeb.enclosingScrollView, let stillCell = cell,
                           let enterEvent = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                                   timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                                                   eventNumber: 0, trackingNumber: 0, userData: nil),
                           let exitEvent = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
                                                                  timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                                                  eventNumber: 0, trackingNumber: 0, userData: nil) {
                            let clip = scroll.contentView
                            let saved = clip.bounds.origin
                            stillCell.mouseEntered(with: enterEvent)
                            _ = try? await staticWeb.evaluateJavaScript("window.flotion.point('n:first')")
                            clip.scroll(to: NSPoint(x: saved.x, y: max(0, saved.y > 60 ? saved.y - 60 : saved.y + 60)))
                            scroll.reflectScrolledClipView(clip)
                            await pause(120)
                            let afterScroll = try? await staticWeb.evaluateJavaScript("window.flotion.state().kind + ':' + document.getElementById('stage').hasAttribute('data-lens-on')") as? String
                            check(afterScroll == "rest:false", "scrolling the note lets go of a pointed part on a still figure, got \(String(describing: afterScroll))")
                            _ = try? await staticWeb.evaluateJavaScript("window.flotion.pick('n:first')")
                            clip.scroll(to: saved)
                            scroll.reflectScrolledClipView(clip)
                            await pause(120)
                            let keptAfterScroll = try? await staticWeb.evaluateJavaScript("window.flotion.state().kind + ':' + document.getElementById('stage').hasAttribute('data-lens-on')") as? String
                            check(keptAfterScroll == "kept:true", "scrolling the note keeps a kept part on a still figure, got \(String(describing: keptAfterScroll))")
                            _ = try? await staticWeb.evaluateJavaScript("window.flotion.release()")
                            stillCell.mouseExited(with: exitEvent)
                        }
                        // Real NSEvent click on a still figure keeps it, does not focus the part, and Esc lets go.
                        table.scrollRowToVisible(row)
                        table.layoutSubtreeIfNeeded()
                        w.displayIfNeeded()
                        _ = try? await staticWeb.takeSnapshot(configuration: nil)
                        if let pt = try? await staticWeb.evaluateJavaScript("""
                            (() => {
                              const el = document.querySelector('.lens-hit[data-k="n:first"]');
                              if (!el) return null;
                              const r = el.getBoundingClientRect();
                              return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
                            })()
                            """) as? [String: Double], let px = pt["x"], let py = pt["y"] {
                            let local = NSPoint(x: px, y: staticWeb.isFlipped ? py : staticWeb.bounds.height - py)
                            let winPt = staticWeb.convert(local, to: nil)
                            if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: winPt, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                               let up = NSEvent.mouseEvent(with: .leftMouseUp, location: winPt, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) {
                                w.makeFirstResponder(staticWeb)
                                table.mouseDown(with: down)
                                table.mouseUp(with: up)
                            }
                            await pause(120)
                            let st = try? await staticWeb.evaluateJavaScript("window.flotion.state().kind + ':' + (document.activeElement?.getAttribute?.('data-k') || document.activeElement?.id || '')") as? String
                            check(st == "kept:fig", "real mouse click on still figure keeps part and focuses fig, got \(String(describing: st))")
                            if let kd = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53),
                               let ku = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                                w.makeFirstResponder(staticWeb)
                                w.sendEvent(kd)
                                w.sendEvent(ku)
                            }
                            await pause(80)
                            let afterEsc = try? await staticWeb.evaluateJavaScript("window.flotion.state().kind") as? String
                            check(afterEsc == "rest", "Esc after real mouse click lets go on still figure, got \(String(describing: afterEsc))")
                        }
                    } else {
                        check(false, "the still figure has a web view for pointing and scroll checks")
                    }
                    let captionPoint = NSPoint(x: rect.midX, y: rect.minY + 20)
                    let captionHit = table.hitTest(table.convert(captionPoint, to: table.superview)) as? DiagramBlockCell
                    check(captionHit != nil, "a click on a static diagram caption targets block selection")
                    if let click = NSEvent.mouseEvent(with: .leftMouseDown, location: table.convert(captionPoint, to: nil),
                                                       modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        table.mouseDown(with: click)
                    }
                    check(controller.selectedDiagramID == block.id && cell?.isBlockSelected == true && cell?.actionsButton.isHidden == false,
                          "clicking the caption selects it, highlights it and reveals its actions")
                    snapshot("07-diagram-selected")
                    pressDiagramKey("\u{7F}", code: 51, in: table)
                    check(controller.selectedDiagramID == nil && editor.index(of: block.id) == nil,
                          "Delete removes the selected final diagram")
                    await waitFor { (try? workspace.block(id: block.id)) == nil }
                    check((try? workspace.block(id: block.id)) == nil, "diagram deletion is saved")
                    editor.undo()
                    await waitFor { (try? workspace.block(id: block.id)) != nil }
                    check(editor.blocks.last?.id == block.id && (try? workspace.block(id: block.id))?.id == block.id,
                          "undo restores the same diagram to the page and database")
                    if let item = controller.diagramMenu(for: block.id)?.items.first(where: { $0.title == "Delete figure" }), let action = item.action {
                        NSApp.sendAction(action, to: item.target, from: item)
                    }
                    check(editor.index(of: block.id) == nil, "the diagram actions menu deletes the diagram")
                } else {
                    check(false, "the static diagram is available for selection")
                }
            } else {
                check(false, "a static diagram can be created for the selection test")
            }
        }

        // Scripted providers exercise the same model selection as the real Assistant.
        if let ai = model.ai {
            ai.setEnabled(true, for: .claudeDefault)
            ai.selectModel(AssistantModel.claudeDefault.id)
            await ai.refreshStatus()
            check(ai.status == .ready(plan: "test"), "the assistant reports ready")
            // The View menu's ⌘J item names what it will do. SwiftUI sets menu titles as a menu
            // opens, so open each one first.
            func assistantMenuTitle() -> String? {
                let menus = NSApp.mainMenu?.items.compactMap(\.submenu) ?? []
                for menu in menus { menu.delegate?.menuNeedsUpdate?(menu) }
                return menus.flatMap(\.items).first { $0.keyEquivalent == "j" && $0.keyEquivalentModifierMask == .command }?.title
            }
            ai.isPanelOpen = false
            await waitFor(2) { assistantMenuTitle() == "Show Assistant" }
            check(assistantMenuTitle() == "Show Assistant", "with the panel closed the menu offers Show Assistant, got \(assistantMenuTitle() ?? "nil")")
            ai.isPanelOpen = true
            await waitFor(2) { assistantMenuTitle() == "Hide Assistant" }
            check(assistantMenuTitle() == "Hide Assistant", "with the panel open the menu offers Hide Assistant, got \(assistantMenuTitle() ?? "nil")")
            await pause(400)
            let before = model.editor?.blocks.count ?? 0
            await model.sendChat("Summarize this page")
            await waitFor { !ai.chat.isRunning && ai.chat.messages.count == 2 }
            await waitFor { (model.editor?.blocks.count ?? 0) == before + 1 }
            let reply = ai.chat.messages.last
            check(ai.chat.messages.count == 2 && reply?.text == "Added a summary to the end of the page.", "the chat reply streams into the panel")
            check(reply?.tools.map(\.label) == ["Adding content"], "tool activity is shown, got \(reply?.tools.map(\.label) ?? [])")
            check(reply?.changeCount == 1, "the reply knows it made one change, got \(reply?.changeCount ?? -1)")
            check(model.editor?.blocks.count == before + 1 && model.editor?.blocks.last?.plainText == "Summary added by the assistant.",
                  "the assistant's edit appears live in the open page")
            await pause(500)
            snapshot("08-assistant-panel")
            if let reply {
                await ai.chat.undo(reply.id)
                await waitFor { (model.editor?.blocks.count ?? 0) == before }
                check(model.editor?.blocks.count == before, "Undo on the reply removes its change from the page")
            }

            // Edit with assistant on a selection.
            func findTextView(_ view: NSView?, containing text: String) -> BlockTextView? {
                guard let view else { return nil }
                if let tv = view as? BlockTextView, tv.string == text { return tv }
                for sub in view.subviews { if let found = findTextView(sub, containing: text) { return found } }
                return nil
            }
            if let tv = findTextView(window()?.contentView, containing: "Last line"), let controller = tv.controller {
                window()?.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                tv.setSelectedRange(NSRange(location: 0, length: 4))
                await waitFor(2) { model.selection != nil }
                check(model.selection?.text == "Last", "selecting text is tracked for the assistant (first responder is the block: \(window()?.firstResponder === tv), responder: \(String(describing: window()?.firstResponder).prefix(60)), delegate set: \(tv.delegate != nil), controller selection: \(String(describing: controller.currentSelection?.text)))")
                check(controller.aiButton.isHidden == false && controller.aiButton.superview != nil, "the Edit with assistant button appears at the selection")
                controller.editSelectionWithAI()
                await pause(300)
                check(controller.inlinePopover?.isShown == true, "the inline prompt opens")
                if let view = controller.inlinePopover?.contentViewController?.view { snapshot("10b-inline-edit", view: view) }
                controller.inlineModel?.run("Make shorter")
                await waitFor { controller.inlineModel?.phase != .running }
                check(controller.inlineModel?.phase == .done && controller.inlineModel?.preview == "A shorter **sentence**.",
                      "the rewrite streams into a preview without touching the page")
                check(tv.string == "Last line", "the page is unchanged until the edit is accepted")
                let blockID = tv.blockID
                controller.finishInlineEdit(controller.inlineModel?.preview ?? "", blockID: blockID, range: NSRange(location: 0, length: 4), below: false)
                await pause(200)
                let edited = model.editor?.blocks.first { $0.id == blockID }
                check(edited?.plainText == "A shorter sentence. line", "accepting replaces only the selection, got \(edited?.plainText ?? "nil")")
                check(edited?.runs.contains { $0.text == "sentence" && $0.marks.contains(.bold) } == true, "Markdown in the result becomes formatting")
                check(controller.inlinePopover == nil && controller.aiButton.isHidden, "the prompt and button go away afterwards")
                model.editor?.undo()
                check(model.editor?.blocks.first { $0.id == blockID }?.plainText == "Last line", "one Undo reverts the AI edit")
            } else {
                check(false, "the 'Last line' block is on screen for the inline edit test")
            }

            // The chat composer: Shift-Return breaks the line, Return sends.
            // SwiftUI keeps its accessibility identifier off the AppKit view, so find the field by its hint.
            func findField(_ view: NSView?, placeholder: String) -> NSTextField? {
                guard let view else { return nil }
                if let field = view as? NSTextField, field.isEditable, field.placeholderText == placeholder { return field }
                for sub in view.subviews { if let found = findField(sub, placeholder: placeholder) { return found } }
                return nil
            }
            func pressReturn(shift: Bool) {
                guard let w = window(), let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: w.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36) else { return }
                w.sendEvent(event)
            }
            // SwiftUI only routes key presses to a focused field while the app is active. A test run
            // that does not have focus (the user is working in another app) cannot check this.
            if !NSApp.isActive {
                log.append("skip Shift-Return in the chat composer: needs keyboard focus; run FLOTION_FOREGROUND=1 Scripts/selftest.sh")
            } else if let field = findField(window()?.contentView, placeholder: AIPanelView.placeholder(
                pageTitle: model.title, hasSelection: model.selection != nil, workspaceTools: ai.provider.supportsWorkspaceTools)),
                      window()?.makeFirstResponder(field) == true,
               let editor = window()?.firstResponder as? NSTextView {
                let sent = ai.chat.messages.count
                editor.insertText("line one", replacementRange: editor.selectedRange())
                pressReturn(shift: true)
                editor.insertText("line two", replacementRange: editor.selectedRange())
                await pause()
                check(editor.string == "line one\nline two", "Shift-Return in the chat composer adds a line break, got \(editor.string.debugDescription)")
                check(ai.chat.messages.count == sent, "Shift-Return does not send the message")
                snapshot("10-composer-two-lines")
                pressReturn(shift: false)
                await waitFor { !ai.chat.isRunning && ai.chat.messages.count == sent + 2 }
                check(ai.chat.messages.count == sent + 2 && ai.chat.messages[sent].text == "line one\nline two",
                      "Return sends both lines as one message")
            } else {
                check(false, "the chat composer can take focus")
            }
        }

        // The slash menu: the caret stays in the line, typing filters, arrows move, Return picks, Esc keeps the text.
        await model.newPage()
        await pause(400)
        key(newline)
        if let tv = responder(), !tv.isTitle, let controller = tv.controller {
            // AppKit drops a freed text view's delegate notices only when the event loop's autorelease pool
            // drains, by address, and a new row's text view at that address then never told the editor about
            // edits. Rebuild that order: free one, make one at its address, let the pool drain, edit the new one.
            let counter = EditCounter()
            weak var freed: BlockTextView?
            var freedAt: UnsafeMutableRawPointer?
            autoreleasepool {
                let spare = BlockTextView.make()
                spare.delegate = counter
                freed = spare
                freedAt = Unmanaged.passUnretained(spare).toOpaque()
            }
            await waitFor { freed == nil }
            var fresh: [BlockTextView] = []
            while fresh.count < 100, fresh.last.map({ Unmanaged.passUnretained($0).toOpaque() }) != freedAt {
                fresh.append(BlockTextView.make())
            }
            if let reused = fresh.last, Unmanaged.passUnretained(reused).toOpaque() == freedAt {
                reused.delegate = counter
                let drained = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: 0, context: nil, subtype: 0x7e, data1: 0, data2: 0)!
                NSApp.postEvent(drained, atStart: false)
                await waitFor { NSApp.currentEvent?.type == .applicationDefined && NSApp.currentEvent?.subtype.rawValue == 0x7e }
                reused.insertText("x", replacementRange: reused.selectedRange())
                check(counter.edits == 1, "a text view made where a freed one was still tells its delegate about edits")
            } else {
                log.append("skip a text view made where a freed one was: no new text view took its memory")
            }
            type("/")
            check(model.editor?.blocks.first?.plainText == "/", "an edit reaches the page after another text view is freed")
            check(controller.slashMenu != nil, "typing / on an empty line opens the slash menu")
            check(controller.slashMenu?.session.matches.count == SlashMenu.blockCommands.count + 2,
                  "the menu lists Ask the assistant to write, Figure and every block type")
            check(responder() === tv, "the caret stays in the line while the menu is open")
            await pause(300)
            if let view = controller.slashMenu?.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("11-slash-menu.png"))
            }
            type("head")
            check(controller.slashMenu?.session.matches.map(\.title) == ["Heading 1", "Heading 2", "Heading 3"],
                  "typing after / filters the menu, got \(controller.slashMenu?.session.matches.map(\.title) ?? [])")
            key(#selector(NSResponder.moveDown(_:)))
            check(controller.slashMenu?.session.selectedCommand?.title == "Heading 2", "Down moves the highlight")
            await pause(300)
            if let view = controller.slashMenu?.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("12-slash-menu-filtered.png"))
            }
            key(newline)
            let first = model.editor?.blocks.first
            check(controller.slashMenu == nil && first?.type == .heading2 && first?.plainText == "",
                  "Return turns the line into the highlighted type and removes /head, got \(first?.type.rawValue ?? "nil") '\(first?.plainText ?? "")'")
            type("Plan ")
            type("/")
            check(controller.slashMenu != nil, "/ after a space opens the menu mid-line")
            key(#selector(NSResponder.cancelOperation(_:)))
            check(controller.slashMenu == nil && responder()?.string == "Plan /", "Esc closes the menu and keeps the text")
            type("and/")
            check(controller.slashMenu == nil, "a / inside a word, as in and/or, does not open the menu")
        } else {
            check(false, "a new page has an empty line to type / into")
        }

        // Quick find
        if let workspace = model.workspace {
            let hits = (try? workspace.search("handsh")) ?? []
            check(hits.isEmpty, "diagram sources are not indexed as page text")
            let byBody = (try? workspace.search("paragraph bold")) ?? []
            check(byBody.first?.pageTitle == "Smoke test", "search finds the page by its content")
            model.showQuickFind = true
            await pause(300)
            snapshot("09-quick-find")
            model.showQuickFind = false
        }

        // The Textbook look, on nested pages with every kind of block: the breadcrumb, the edited line,
        // figure numbers, the assistant's prefill, to-dos, appearance changes and page icons.
        func visibleCells<Cell: NSView>(_ type: Cell.Type, in table: NSTableView) -> [Cell] {
            let rows = table.rows(in: table.visibleRect)
            return (rows.lowerBound..<rows.upperBound).compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: false) as? Cell }
        }
        if let workspace = model.workspace, let ai = model.ai, let controller = findController(),
           let parent = try? workspace.createPage(title: "Distributed systems") {
            let flow = """
                flow right
                client: Client
                api: API
                redis: Redis
                client -> api -> redis
                """
            let everyBlock = """
                Reads go to Redis first. A write goes to Postgres, then deletes the key with `DEL post:7` so nobody reads a stale copy. The [design notes](https://example.com/notes) have more.

                ## Read path

                ### What went wrong

                - Two writers raced, and the older value won
                - The key had no time to live

                1. Read the key
                2. Fall back to the database

                - [x] Pick a time to live for post keys
                - [ ] Measure the hit rate for a week

                > A cache is a promise that something was true recently.

                ```
                GET post:7
                ```

                ---

                # Further reading
                """
            let page = try? workspace.createPage(title: "Caching", parentID: parent.id, blocks: MarkdownCodec.parse(everyBlock))
            let consensus = try? workspace.createPage(title: "Consensus", parentID: parent.id, icon: "📐")
            let queues = try? workspace.createPage(title: "Queues", parentID: parent.id)
            if let page, let consensus, let queues,
               let blocks = try? workspace.blocks(pageID: page.id),
               let readPath = blocks.first(where: { $0.plainText == "Read path" }),
               let divider = blocks.first(where: { $0.type == .divider }) {
                _ = try? workspace.createDiagram(pageID: page.id, title: "Reading through a cache", format: .flow, source: flow, at: .after(readPath.id))
                _ = try? workspace.insertBlocks(pageID: page.id, MarkdownCodec.parse("""
                    [Consensus](\(MarkdownCodec.pageLinkPrefix)\(consensus.id))

                    [Queues](\(MarkdownCodec.pageLinkPrefix)\(queues.id))
                    """), at: .after(divider.id))
                await model.reloadPages()
                await model.reveal(page.id)
                await pause(400)
                let table = controller.table

                // The breadcrumb names the page's place in the tree, and each page above opens it.
                check(PageBar.ancestors(of: page.id, in: model.pages).map(\.title) == ["Distributed systems"],
                      "the breadcrumb lists the pages above the open one")
                check(PageBar.ancestors(of: parent.id, in: model.pages).isEmpty, "a top-level page has no breadcrumb to show")
                // The breadcrumb's links open the pages above, as its buttons do.
                if let above = PageBar.ancestors(of: page.id, in: model.pages).first {
                    await model.reveal(above.id)
                    check(model.selectedPageID == parent.id, "a page in the breadcrumb opens that page")
                    await model.open(page.id)
                    await pause(300)
                }

                // Page icons show only where the user set one: in the sidebar and in sub-page links.
                let linkRows = (model.editor?.blocks ?? []).enumerated().compactMap { $0.element.type == .pageLink ? $0.offset + 1 : nil }
                if let first = linkRows.first, let last = linkRows.last {
                    table.scrollRowToVisible(last)
                    table.scrollRowToVisible(first)
                    table.layoutSubtreeIfNeeded()
                }
                let links = linkRows.compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? StaticBlockCell }
                    .filter { !$0.label.isHidden }.map(\.label.attributedTitle.string)
                table.scrollRowToVisible(0)
                check(links == ["📐  Consensus", "Queues"], "a sub-page link shows the page's icon only when it has one, got \(links)")
                check(model.pages.first { $0.id == welcomeID }?.icon == nil, "the welcome page has no icon of its own")
                let icons = [consensus, queues].map { page in model.pages.first { $0.id == page.id }.flatMap(SidebarView.icon(for:)) }
                check(icons == ["📐", nil], "the sidebar shows an icon only for a page that has one, got \(icons)")

                ai.isPanelOpen = false
                await pause(400)
                window()?.displayIfNeeded()
                snapshot("13-textbook-page")
                // A hairline under the page bar shows only while the page is scrolled away from its top.
                let scroll = controller.scrollView, clip = scroll.contentView
                let ruleAtTop = scroll.topRule.isHidden
                clip.scroll(to: NSPoint(x: 0, y: 240))
                scroll.reflectScrolledClipView(clip)
                window()?.displayIfNeeded()
                let ruleScrolled = !scroll.topRule.isHidden
                snapshot("13b-textbook-scrolled")
                clip.scroll(to: .zero)
                scroll.reflectScrolledClipView(clip)
                check(ruleAtTop && ruleScrolled && scroll.topRule.isHidden, "the rule under the page bar shows only while the page is scrolled")
                ai.isPanelOpen = true
                if let w = window() {
                    let frame = w.frame
                    w.setFrame(NSRect(origin: frame.origin, size: NSSize(width: 820, height: frame.height)), display: true)
                    await pause(500)
                    snapshot("14-narrow-with-assistant")
                    // Too narrow for the figure's menu button left of the figure: it must stay on the page.
                    if let row = model.editor?.blocks.firstIndex(where: { $0.type == .diagram }).map({ $0 + 1 }) {
                        table.scrollRowToVisible(row)
                        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? DiagramBlockCell,
                           controller.selectDiagram(cell.blockID) {
                            cell.layoutSubtreeIfNeeded()
                            await pause(200)
                            window()?.displayIfNeeded()
                            snapshot("14b-narrow-figure-menu")
                            let button = cell.actionsButton.frame, title = cell.titleLabel.frame
                            check(cell.bounds.contains(button) && !button.intersects(title) && !cell.actionsButton.isHidden,
                                  "on a narrow page the figure's menu button stays in its row, clear of the title, got \(button) in \(cell.bounds.size), title \(title)")
                            controller.clearDiagramSelection()
                        } else {
                            check(false, "the figure can be selected on a narrow page")
                        }
                    }
                    w.setFrame(frame, display: true)
                    await pause(300)
                }
                model.showQuickFind = true
                await pause(300)
                snapshot("09b-quick-find-nested")
                model.showQuickFind = false

                // A to-do's box is still a real checkbox: clicking it toggles the block.
                if let todo = visibleCells(TextBlockCell.self, in: table).first(where: { $0.blockTextView.string == "Measure the hit rate for a week" }) {
                    let id = todo.blockTextView.blockID
                    todo.checkbox.performClick(nil)
                    check(model.editor?.blocks.first { $0.id == id }?.props.checked == true && todo.checkbox.state == .on,
                          "clicking an empty box checks the to-do")
                    todo.checkbox.performClick(nil)
                    check(model.editor?.blocks.first { $0.id == id }?.props.checked != true && todo.checkbox.state == .off,
                          "clicking it again clears it")
                } else {
                    check(false, "the open to-do is on screen")
                }

                // Layer colours are fixed CGColors; they must follow a switch between light and dark.
                let codeRow = model.editor?.blocks.firstIndex { $0.plainText == "GET post:7" }.map { $0 + 1 }
                let lineRow = model.editor?.blocks.firstIndex { $0.type == .divider }.map { $0 + 1 }
                if let codeRow, let lineRow {
                    table.scrollRowToVisible(lineRow)
                    table.scrollRowToVisible(codeRow)
                    table.layoutSubtreeIfNeeded()
                }
                if let w = window(),
                   let code = codeRow.flatMap({ table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? TextBlockCell }),
                   let line = lineRow.flatMap({ table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? StaticBlockCell }),
                   !line.line.isHidden {
                    func resolved(_ color: NSColor, _ name: NSAppearance.Name) -> CGColor? {
                        var out: CGColor?
                        NSAppearance(named: name)?.performAsCurrentDrawingAppearance { out = color.cgColor }
                        return out
                    }
                    var followed = true
                    let appAppearance = NSApp.appearance
                    for name in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
                        NSApp.appearance = NSAppearance(named: name)
                        w.displayIfNeeded()
                        // The change reaches the views on a later pass, which a busy machine delays.
                        func follows() -> Bool {
                            code.backdrop.layer?.backgroundColor == resolved(Theme.wash, name)
                                && line.line.layer?.backgroundColor == resolved(Theme.rule, name)
                        }
                        await waitFor(3, follows)
                        followed = followed && follows()
                    }
                    NSApp.appearance = appAppearance
                    await pause(200)
                    check(followed, "code backdrops and dividers change colour with the appearance")
                } else {
                    check(false, "a code block and a divider are on screen for the appearance check")
                }

                // The assistant's prefill, from a slash command, keeps what the user had typed.
                ai.draft = "Keep this draft"
                let sentBefore = ai.chat.messages.count
                controller.focusEnd()
                await pause()
                type("/")
                type("fig")
                check(controller.slashMenu?.session.selectedCommand?.action == .figure, "/fig finds the Figure command")
                key(newline)
                await pause()
                check(ai.isPanelOpen && ai.draft == "Keep this draft\nAdd a figure to this page that shows ",
                      "/figure opens the assistant with a request to finish, after the draft, got \(ai.draft.debugDescription)")
                check(model.editor?.blocks.last?.plainText == "" && ai.chat.messages.count == sentBefore,
                      "choosing Figure removes /fig from the line and sends nothing")
                if needsFocus("the prefilled composer has the keyboard, caret after the text") {
                    let editor = window()?.firstResponder as? NSTextView
                    check(editor?.isFieldEditor == true && editor?.selectedRange() == NSRange(location: (ai.draft as NSString).length, length: 0),
                          "the prefilled composer has the keyboard, caret after the text")
                }
                ai.draft = ""
            } else {
                check(false, "the nested pages with every block type are created")
            }

            // Figures are numbered from the top; changing only the number never reloads a drawing.
            if let figures = try? workspace.createPage(title: "Figures", blocks: MarkdownCodec.parse("Two small figures.")),
               let (_, first) = try? workspace.createDiagram(pageID: figures.id, title: "First", format: .flow, source: flow),
               let (_, second) = try? workspace.createDiagram(pageID: figures.id, title: "Second", format: .flow, source: flow) {
                await model.reloadPages()
                await model.open(figures.id)
                await pause(800)
                let table = controller.table
                func figure(_ id: String) -> DiagramBlockCell? { visibleCells(DiagramBlockCell.self, in: table).first { $0.blockID == id } }
                func numbers() -> [String] {
                    (model.editor?.blocks ?? []).filter { $0.type == .diagram }.map { figure($0.id)?.numberLabel.stringValue ?? "none" }
                }
                let title = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? TitleCell
                check(title?.editedLabel.stringValue.hasPrefix("Edited today at ") == true,
                      "under the title: when the page was edited, got \(title?.editedLabel.stringValue ?? "nil")")
                check(numbers() == ["Fig. 1", "Fig. 2"], "figures are numbered from the top, got \(numbers())")
                if let editor = model.editor, let cell = figure(second.id) {
                    let loads = cell.loads
                    editor.delete(first.id)
                    await pause()
                    check(numbers() == ["Fig. 1"] && figure(second.id) === cell && cell.loads == loads,
                          "deleting a figure renumbers the next without reloading it, got \(numbers())")
                    check(title?.editedLabel.stringValue == "Edited just now", "after an edit the line says just now")
                    editor.undo()
                    await pause(600)
                    check(numbers() == ["Fig. 1", "Fig. 2"] && figure(second.id)?.loads == loads,
                          "undo numbers both again, got \(numbers())")
                    let firstLoads = figure(first.id)?.loads
                    if let from = editor.index(of: second.id), let to = editor.index(of: first.id) { editor.move(from: from, to: to) }
                    await pause()
                    check(editor.blocks.filter { $0.type == .diagram }.map(\.id) == [second.id, first.id] && numbers() == ["Fig. 1", "Fig. 2"]
                          && figure(second.id)?.numberLabel.stringValue == "Fig. 1" && figure(second.id)?.loads == loads
                          && figure(first.id)?.loads == firstLoads,
                          "moving a figure up renumbers both without reloading either")
                    if let item = controller.diagramMenu(for: first.id)?.items.first(where: { $0.title == "Change with assistant" }), let action = item.action {
                        ai.draft = "Keep this draft"
                        NSApp.sendAction(action, to: item.target, from: item)
                        check(ai.isPanelOpen && ai.draft == "Keep this draft\nChange Fig. 2 so that ",
                              "Change with assistant prefills the composer with the figure's number, got \(ai.draft.debugDescription)")
                        ai.draft = ""
                    } else {
                        check(false, "a figure's menu offers Change with assistant")
                    }
                    controller.clearDiagramSelection()
                    _ = try? workspace.createDiagram(pageID: figures.id, title: "Third", format: .flow, source: flow, at: .start,
                                                    context: ChangeContext(actor: "selftest"))
                    await waitFor { (model.editor?.blocks.filter { $0.type == .diagram }.count ?? 0) == 3 }
                    await pause(300)
                    check(numbers() == ["Fig. 1", "Fig. 2", "Fig. 3"] && figure(second.id)?.numberLabel.stringValue == "Fig. 2"
                          && figure(second.id)?.loads == loads && figure(first.id)?.loads == firstLoads,
                          "a figure inserted above renumbers the rest without reloading them, got \(numbers())")
                } else {
                    check(false, "the figures are on screen")
                }
            } else {
                check(false, "a page with two figures is created")
            }
            let now = Date()
            let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
            let older = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now
            check(EditorController.editedText(yesterday, justNow: false, now: now).hasPrefix("Edited yesterday at ")
                  && EditorController.editedText(older, justNow: false, now: now) == "Edited " + older.formatted(.dateTime.day().month(.abbreviated).year()),
                  "older edits read yesterday at a time, then a date")
        }

        if let welcomeID {
            await model.open(welcomeID)
            await pause(300)
            check(model.title == "Getting started", "switching pages loads the other page")
            snapshot("04-welcome")

            // Page switches reuse the rows' cells instead of building new ones each time.
            if let smokeID = model.pages.first(where: { $0.title == "Smoke test" })?.id,
               let controller = findController() {
                await model.open(smokeID); await pause(300)
                await model.open(welcomeID); await pause(300)
                let built = controller.cellsCreated
                for id in [smokeID, welcomeID, smokeID, welcomeID] {
                    await model.open(id)
                    await pause(300)
                }
                check(controller.cellsCreated == built, "switching between pages already shown builds no new cells, built \(controller.cellsCreated - built)")
                check(model.title == "Getting started" && model.editor?.blocks.count == 10, "the welcome page shows again after reused cells")
                snapshot("04b-welcome-reused")
            }
        }

        // Scrolling a long page both ways and switching pages: every row on screen shows its own
        // block, in its own row view, and no cell is in two rows. (Taking cells out of rows while
        // scrolling once left rows blank or showing another block's text.)
        if let workspace = model.workspace, let controller = findController(), let welcomeID {
            let types: [BlockType] = [.paragraph, .heading2, .bullet, .todo, .numbered, .quote, .code, .divider, .paragraph]
            let drafts = (0..<300).map { i -> Block in
                let type = types[i % types.count]
                return Block(type, type == .divider ? "" : "row \(i) " + String(repeating: "word ", count: (i * 13) % 40))
            }
            if let long = try? workspace.createPage(title: "Long scrolling page"), (try? workspace.insertBlocks(pageID: long.id, drafts)) != nil {
                await model.reloadPages()
                let table = controller.table
                var problems: [String] = []
                func audit(_ when: String) {
                    guard let editor = model.editor else { return }
                    let rows = table.rows(in: table.visibleRect)
                    var seen: [ObjectIdentifier: Int] = [:]
                    for row in rows.lowerBound..<rows.upperBound {
                        guard let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) else {
                            problems.append("\(when): row \(row) has no cell"); continue
                        }
                        if let other = seen.updateValue(row, forKey: ObjectIdentifier(view)) {
                            problems.append("\(when): rows \(other) and \(row) share one cell")
                        }
                        if view.window == nil || view.superview !== table.rowView(atRow: row, makeIfNecessary: false) {
                            problems.append("\(when): row \(row)'s cell is not in its row")
                        }
                        if row >= 1, row <= editor.blocks.count, let cell = view as? TextBlockCell {
                            let block = editor.blocks[row - 1]
                            if cell.blockTextView.blockID != block.id || cell.blockTextView.string != block.plainText {
                                problems.append("\(when): row \(row) shows another block's text")
                            }
                        }
                    }
                }
                func scroll(to y: CGFloat, _ when: String) async {
                    guard let scroll = table.enclosingScrollView else { return }
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    window()?.displayIfNeeded()
                    await Task.yield()
                    window()?.displayIfNeeded()
                    audit(when)
                }
                await model.open(long.id); await pause(300)
                for pass in 0..<2 {
                    var y: CGFloat = 0
                    while y < table.frame.height { y += 97; await scroll(to: y, "pass \(pass) down") }
                    while y > 0 { y -= 151; await scroll(to: y, "pass \(pass) up") }
                    await scroll(to: table.frame.height / 2, "pass \(pass) middle")
                    await model.open(welcomeID); await pause(200); audit("pass \(pass) welcome")
                    await model.open(long.id); await pause(200); audit("pass \(pass) long page again")
                }
                check(problems.isEmpty, "scrolling and switching pages keep every row's own cell, \(problems.count) problems \(problems.prefix(3))")
            } else {
                check(false, "the long scrolling page is created")
            }
        }

        if let problem = TestHost.savedWindowProblem() {
            check(false, problem)
        } else {
            check(true, "a test run does not restore or save the window")
        }
        do {
            let settings = AppDelegate.ReopenWindow(
                identifier: "com_apple_SwiftUI_Settings_window", canBecomeMain: true, isVisible: true
            )
            let closedMain = AppDelegate.ReopenWindow(
                identifier: "main-1", canBecomeMain: false, isVisible: false
            )
            let minimizedMain = AppDelegate.ReopenWindow(
                identifier: "main-1", canBecomeMain: false, isVisible: false, isMiniaturized: true
            )
            let visibleMain = AppDelegate.ReopenWindow(
                identifier: "main-1", canBecomeMain: true, isVisible: true
            )
            check(AppDelegate.reopenTargetIndex(in: [settings], currentMainIndex: 0) == nil,
                  "reopen ignores a Settings-only window list")
            check(AppDelegate.reopenTargetIndex(in: [settings, closedMain], currentMainIndex: 0) == nil,
                  "reopen returns nil when main is closed and only Settings is open")
            check(AppDelegate.reopenTargetIndex(in: [settings, minimizedMain], currentMainIndex: 0) == 1,
                  "reopen selects a minimized main window even when canBecomeMain is false")
            check(AppDelegate.reopenTargetIndex(in: [settings, visibleMain], currentMainIndex: 0) == 1,
                  "reopen prefers the main window over Settings")
        }
        if TestHost.isBackground {
            let focusBefore = TestHost.focusTakenCount
            let handled = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: true)
            check(handled == false && !NSApp.isActive && TestHost.focusTakenCount == focusBefore,
                  "Dock reopen is ignored during a background test run")
        } else if needsFocus("Dock reopen restores and focuses the main window") {
            if let main = AppDelegate.mainWindow(in: NSApp.windows, currentMain: NSApp.mainWindow) {
                main.miniaturize(nil)
                await waitFor { main.isMiniaturized }
                let handled = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
                await waitFor { !main.isMiniaturized && main.isKeyWindow }
                check(handled == false && !main.isMiniaturized && main.isKeyWindow,
                      "Dock reopen restores the miniaturized main window and makes it key")
            } else {
                check(false, "a main window exists for the Dock reopen test")
            }
        }
        // Run the follow-up edit checks after the focus-sensitive editor interactions.
        if let ai = model.ai, let smokeID = model.pages.first(where: { $0.title == "Smoke test" })?.id {
            await model.open(smokeID)
            await pause(200)
            let before = model.editor?.blocks.count ?? 0
            let priorMessages = ai.chat.messages.count
            let alternatives = AssistantModel.suggested.filter { $0.service != .claude }
            check(alternatives.count == 2, "ChatGPT and Antigravity are available in Settings")
            let discovered = ai.allModels.filter { $0.alias == "codex-test" || $0.alias == "agy-test" }
            check(discovered.count == 2 && discovered.allSatisfy { ai.visibleModels.contains($0) },
                  "discovered account models appear in the picker automatically")
            if let model = discovered.first {
                ai.selectModel(model.id)
                check(ai.selectedModel == model, "a discovered model can be selected")
                let restored = AIController(workspace: ai.workspace)
                check(restored.selectedModel == model && restored.visibleModels.contains(model),
                      "cached discovered models load immediately on relaunch before refreshing")
                await restored.refreshStatus()
                check(restored.selectedModel == model, "the discovered model selection survives relaunch")
                restored.applyInspection(AccountInspection(status: nil, models: nil), for: model.service)
                check(restored.statuses[model.service] == .ready(plan: "test") && restored.failedStatusChecks.contains(model.service)
                      && restored.visibleModels.contains(model) && restored.selectedModel == model,
                      "a transient status failure preserves provider status, cached models, and selection")
                restored.applyInspection(AccountInspection(status: .ready(plan: nil), models: nil), for: model.service)
                check(restored.visibleModels.contains(model) && restored.selectedModel == model,
                      "a failed catalog fetch preserves previously cached models and selection")
                ai.setEnabled(false, for: model)
                await ai.refreshStatus()
                check(!ai.visibleModels.contains(model), "refreshing keeps a discovered model hidden")
                let restoredHidden = AIController(workspace: ai.workspace)
                await restoredHidden.refreshStatus()
                check(!restoredHidden.visibleModels.contains(model), "a hidden discovered model stays hidden after relaunch")
                ai.setEnabled(true, for: model)
                ai.selectModel(AssistantModel.claudeDefault.id)
            }
            for (index, alternative) in alternatives.enumerated() {
                ai.setEnabled(false, for: alternative)
                check(!ai.visibleModels.contains(alternative), "a hidden model is absent from the picker")
                ai.setEnabled(true, for: alternative)
                ai.selectModel(alternative.id)
                let restored = AIController(workspace: ai.workspace)
                check(restored.selectedModel == alternative && restored.visibleModels.contains(alternative), "model choice and visibility persist")
                await model.sendChat("Add a follow-up summary to this page")
                await waitFor { !ai.chat.isRunning && ai.chat.messages.count == priorMessages + (index + 1) * 2 }
                await waitFor { (model.editor?.blocks.count ?? 0) == before + 1 }
                let followUp = ai.chat.messages.last
                check(followUp?.text == "Added a summary to the end of the page." && followUp?.modelLabel == alternative.label,
                      "\(alternative.service.label) takes the follow-up in the same chat")
                check(followUp?.tools.map(\.label) == ["Adding content"] && followUp?.changeCount == 1
                      && model.editor?.blocks.count == before + 1, "\(alternative.service.label) edits the page and reports the change")
                if alternative.service == .openAI {
                    await pause(150)
                    snapshot("08b-assistant-model-switch")
                    if let dir = ProcessInfo.processInfo.environment["FLOTION_DOCSHOTS"] {
                        snapshot("assistant-panel", in: URL(fileURLWithPath: dir))
                    }
                }
                if let followUp {
                    await ai.chat.undo(followUp.id)
                    await waitFor { (model.editor?.blocks.count ?? 0) == before }
                    check(model.editor?.blocks.count == before, "Undo reverts the \(alternative.service.label) edit")
                }
                ai.setEnabled(false, for: alternative)
                check(ai.selectedModel == .claudeDefault && !ai.visibleModels.contains(alternative),
                      "hiding the active model selects an available model")
            }
        } else {
            check(false, "the smoke page is available for ChatGPT and Antigravity")
        }

        // FLOTION_DOCSHOTS=<dir>: the README's figures, from its own Flow sources, set on a page as the app shows them.
        if let dir = ProcessInfo.processInfo.environment["FLOTION_DOCSHOTS"], let workspace = model.workspace,
           let ai = model.ai, let controller = findController() {
            let pipeline = """
                flow right
                push: Push commit {shape: pill}
                build: Build
                test: Tests pass? {shape: diamond}
                deploy: Deploy
                fix: Fix failure

                push -> build -> test
                test -> deploy: yes
                test -> fix: no
                fix -> build {style: dashed}
                """
            let cache = """
                flow right
                browser: Browser {shape: pill}
                api: Feed API
                group storage "Storage" {
                  redis: Redis {shape: database}
                  db: Postgres {shape: database}
                }

                browser -> api
                api -> redis
                api -> db

                step "Request": The browser asks for its feed.
                  send browser -> api: GET /feed

                step "Cache miss": The API checks Redis and finds no cached feed.
                  focus api, redis
                  send api -> redis: lookup
                  tag redis: miss
                  mark redis: warn

                step "Read from storage": The API fetches the feed from Postgres.
                  focus api, db
                  send api -> db: read feed

                step "Respond": The API returns the feed to the browser.
                  send api -> browser: 200 OK
                  tag browser: feed loaded
                  mark browser: good
                """
            ai.isPanelOpen = false
            let shots: [(file: String, title: String, source: String, step: Int)] = [
                ("flow-release-pipeline", "Release pipeline", pipeline, 0),
                ("flow-cache-miss", "Feed request with a cache miss", cache, 1),
                ("flow-cache-response", "Feed request with a cache miss", cache, 3),
            ]
            for shot in shots {
                guard let page = try? workspace.createPage(title: shot.title),
                      (try? workspace.createDiagram(pageID: page.id, title: shot.title, format: .flow, source: shot.source)) != nil else { continue }
                await model.reloadPages()
                await model.open(page.id)
                await pause(500)
                guard let cell = visibleCells(DiagramBlockCell.self, in: controller.table).first, let web = cell.webView,
                      let root = window()?.contentView else { continue }
                for _ in 0..<100 {
                    if (try? await web.evaluateJavaScript("!!window.flotion") as? Bool) == true { break }
                    await pause(50)
                }
                _ = try? await web.evaluateJavaScript("window.flotion.go(\(shot.step))")
                await pause(2500) // the step's messages land and its transitions finish
                window()?.displayIfNeeded()
                // The figure with a margin of page around it: from the caption to the end of the step controls.
                let column = Theme.contentColumn(in: cell.bounds.width)
                let area = root.convert(NSRect(x: column.x - 24, y: 0, width: column.width + 48, height: cell.bounds.height + 8), from: cell)
                if let rep = root.bitmapImageRepForCachingDisplay(in: area) {
                    root.cacheDisplay(in: area, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(shot.file + ".png"))
                }
            }
            ai.isPanelOpen = true
            await pause(300)
        }

        // Render the Settings window after the tests that use the editor's first responder.
        if let ai = model.ai, let antigravity = AssistantModel.suggested.first(where: { $0.service == .antigravity }) {
            ai.setEnabled(true, for: antigravity)
            ai.selectModel(antigravity.id)
            let settingsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 580),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
            let settings = NSHostingView(rootView: SettingsView(model: model))
            settingsWindow.contentView = settings
            settings.layoutSubtreeIfNeeded()
            await pause(150)
            snapshot("08c-assistant-model-settings", view: settings)
            ai.setEnabled(false, for: antigravity)
        }

        if let workspace = model.workspace {
            let defaults = AppDefaults.store
            defaults.set(Data(#"[{"service":"openAI","alias":"saved-custom","name":"Saved model"},{"service":"gemini","alias":"gemini-3.5-flash","name":"Old Gemini"}]"#.utf8),
                         forKey: "assistantCustomModels")
            defaults.set(Data(#"{"gemini":[{"service":"gemini","alias":"gemini-3.5-flash","name":"Old Gemini"}],"antigravity":[{"service":"antigravity","alias":"agy-cached","name":"Cached Antigravity"}]}"#.utf8),
                         forKey: "assistantCachedCatalogs")
            defaults.set(["gemini:gemini-3.5-flash", "openAI:saved-custom"], forKey: "assistantEnabledModels")
            defaults.set("gemini:gemini-3.5-flash", forKey: "assistantModel")
            let migrated = AIController(workspace: workspace)
            check(migrated.selectedModel.service == .antigravity && migrated.selectedModel.alias.isEmpty,
                  "a saved Gemini selection migrates to the Antigravity account default")
            check(migrated.customModels.contains { $0.id == "openAI:saved-custom" },
                  "migrating Gemini preserves custom models for other providers")
            check(!migrated.allModels.contains { $0.alias == "gemini-3.5-flash" },
                  "obsolete Gemini CLI IDs are removed from the picker")
            check(migrated.allModels.contains { $0.id == "antigravity:agy-cached" },
                  "migrating cached catalogs drops legacy Gemini entries while keeping valid providers")

            defaults.set(Data(#"{"openAI":"corrupt","antigravity":[{"service":"antigravity","alias":"agy-kept","name":"Kept Antigravity"},{"service":"antigravity","alias":"agy-stale","name":"Stale Antigravity"}]}"#.utf8),
                         forKey: "assistantCachedCatalogs")
            let isolated = AIController(workspace: workspace)
            check(isolated.modelCatalogs[.openAI] == nil
                  && isolated.modelCatalogs[.antigravity]?.map(\.alias) == ["agy-kept", "agy-stale"],
                  "a corrupt cached catalog for one provider does not discard valid cached catalogs for other providers")
            check(isolated.unverifiedCatalogServices == [.antigravity],
                  "hydrated disk catalogs start in unverifiedCatalogServices")

            isolated.applyInspection(AccountInspection(status: .ready(plan: nil), models: []), for: .antigravity)
            isolated.applyInspection(AccountInspection(status: .ready(plan: nil), models: []), for: .openAI)
            check(isolated.modelCatalogs[.antigravity]?.map(\.alias) == ["agy-kept", "agy-stale"]
                  && isolated.unverifiedCatalogServices.contains(.antigravity)
                  && isolated.modelCatalogs[.openAI] == nil,
                  "an empty live catalog is non-authoritative and preserves existing cached or nil catalogs")

            isolated.applyInspection(AccountInspection(status: .ready(plan: nil), models: [AccountModel(id: "agy-kept", name: "Kept Antigravity")]),
                                     for: .antigravity)
            check(!isolated.unverifiedCatalogServices.contains(.antigravity)
                  && isolated.modelCatalogs[.antigravity]?.map(\.alias) == ["agy-kept"],
                  "an authoritative live catalog clears unverified state and prunes removed cached models")

            let failing = ControllableProbeProvider { _ in nil }
            let cooldownController = AIController(workspace: workspace, injectedProviders: [
                .claude: failing, .openAI: failing, .antigravity: failing,
            ])
            await cooldownController.refreshStatus(force: false)
            let afterFirstFailure = failing.calls
            check(afterFirstFailure == 3 && cooldownController.failedStatusChecks == Set(AssistantService.allCases),
                  "an all-failed refresh marks all providers failed")
            await cooldownController.refreshStatus(force: false)
            check(failing.calls == 6,
                  "an all-failed refresh does not engage the 45-second refresh cooldown")

            failing.setHandler { _ in .ready(plan: "pro") }
            await cooldownController.refreshStatus(force: false)
            check(failing.calls == 9 && cooldownController.statuses[.claude] == .ready(plan: "pro"),
                  "a subsequent refresh runs and records definitive status")
            await cooldownController.refreshStatus(force: false)
            check(failing.calls == 9,
                  "a refresh with a definitive status engages the 45-second cooldown")

            let generationProbe = ControllableProbeProvider { call in
                if call == 1 {
                    try? await Task.sleep(for: .seconds(5))
                    return .signedOut
                }
                return .ready(plan: "max")
            }
            let steadyProbe = ControllableProbeProvider { _ in .ready(plan: nil) }
            let genController = AIController(workspace: workspace, injectedProviders: [
                .claude: generationProbe, .openAI: steadyProbe, .antigravity: steadyProbe,
            ])
            let staleTask = Task { await genController.refreshStatus(force: false) }
            await waitFor(2) { generationProbe.calls >= 1 }
            genController.invalidateModelCaches()
            await genController.refreshStatus(force: false)
            await staleTask.value
            check(generationProbe.calls == 2 && genController.statuses[.claude] == .ready(plan: "max"),
                  "invalidateModelCaches bumps generation and supersedes an older in-flight refresh")

            let missing = ControllableProbeProvider { _ in .notInstalled }
            let timingOut = ControllableProbeProvider { _ in nil }
            let installed = ControllableProbeProvider { _ in .ready(plan: nil) }
            let mixedController = AIController(workspace: workspace, injectedProviders: [
                .claude: missing, .openAI: timingOut, .antigravity: installed,
            ])
            await mixedController.refreshStatus(force: false)
            await mixedController.refreshStatus(force: false)
            check(timingOut.calls == 2 && mixedController.failedStatusChecks == [.openAI],
                  "a refresh where one provider times out does not engage the cooldown, even when another is not installed")

            let recovering = ControllableProbeProvider { call in
                if call == 1 { return nil }
                try? await Task.sleep(for: .milliseconds(600))
                return call == 2 ? .ready(plan: nil) : nil
            }
            let retryController = AIController(workspace: workspace, injectedProviders: [
                .claude: recovering, .openAI: installed, .antigravity: installed,
            ])
            await retryController.refreshStatus(force: false)
            let coldFailure = retryController.failedStatusChecks == [.claude]
            let retry = Task { await retryController.refreshStatus(force: true) }
            await waitFor(1) { recovering.calls >= 2 }
            check(coldFailure && recovering.calls == 2 && retryController.failedStatusChecks.isEmpty
                  && retryController.statuses[.claude] == nil,
                  "Check again after a cold failure shows Checking while the probe runs")
            await retry.value
            check(retryController.statuses[.claude] == .ready(plan: nil) && retryController.failedStatusChecks.isEmpty,
                  "a successful retry records the status")
            await retryController.refreshStatus(force: true)
            check(retryController.failedStatusChecks == [.claude],
                  "Could not check returns when a forced retry fails again")

            let stubFolder = FileManager.default.temporaryDirectory.appendingPathComponent("flotion-codex-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: stubFolder, withIntermediateDirectories: true)
            let codexStub = stubFolder.appendingPathComponent("codex")
            try? """
                #!/bin/bash
                if [[ "$1 $2" == "login status" ]]; then
                    sleep 0.6
                    echo "Logged in using ChatGPT" >&2
                    exit 0
                fi
                exit 1
                """.write(to: codexStub, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codexStub.path)
            let codex = AccountCLIProvider(.codex, executable: codexStub, directory: stubFolder)
            let catalogController = AIController(workspace: workspace, injectedProviders: [
                .claude: installed, .openAI: codex, .antigravity: installed,
            ])
            await catalogController.refreshStatus(force: false)
            let readyWithoutCatalog = catalogController.statuses[.openAI] == .ready(plan: nil)
                && catalogController.modelCatalogs[.openAI] == nil && catalogController.loadingModelCatalogs.isEmpty
            let first = Task { await catalogController.refreshStatus(force: true) }
            await pause(250)
            let loadingDuringProbe = catalogController.loadingModelCatalogs == [.openAI]
            let second = Task { await catalogController.refreshStatus(force: true) }
            await pause(250)
            let loadingAfterSupersede = catalogController.loadingModelCatalogs == [.openAI]
            await first.value
            await second.value
            check(readyWithoutCatalog && loadingDuringProbe && loadingAfterSupersede,
                  "Check again keeps showing the model list as loading while a ready provider is probed")
            check(catalogController.loadingModelCatalogs.isEmpty,
                  "a superseded refresh does not leave a model list loading")
            try? FileManager.default.removeItem(at: stubFolder)
        }

        // Last, since it replaces the main window the earlier checks hold on to.
        if needsFocus("Dock reopen with only Settings open brings the main window back") {
            let settingsItem = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.keyEquivalent == "," }
            if let settingsItem, let appMenu = settingsItem.menu,
               let main = AppDelegate.mainWindow(in: NSApp.windows, currentMain: NSApp.mainWindow) {
                let pageID = model.selectedPageID
                let pageCount = model.pages.count
                func settingsWindow() -> NSWindow? {
                    NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
                }
                appMenu.performActionForItem(at: appMenu.index(of: settingsItem))
                await waitFor { settingsWindow() != nil }
                main.performClose(nil)
                await waitFor { !main.isVisible }
                let onlySettings = settingsWindow() != nil && !main.isVisible
                let handled = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: true)
                func reopened() -> NSWindow? { AppDelegate.mainWindow(in: NSApp.windows, currentMain: NSApp.mainWindow) }
                await waitFor { reopened()?.isKeyWindow == true && model.editor != nil }
                check(onlySettings && handled == false && reopened()?.isVisible == true && reopened()?.isKeyWindow == true,
                      "Dock reopen with only Settings open reopens the main window and makes it key")
                check(model.selectedPageID == pageID && model.pages.count == pageCount,
                      "the reopened main window keeps the open page and does not reload the workspace")
                //closing Settings without a main window would quit the app before the results are written
                if reopened()?.isVisible == true { settingsWindow()?.close() }
                await waitFor { window() === reopened() && findView(BlockTextView.self, in: window()?.contentView) != nil }
                if window() === reopened(), let title = findView(BlockTextView.self, in: window()?.contentView), title.isTitle,
                   let pageID, let workspace = model.workspace {
                    window()?.makeFirstResponder(title)
                    title.setSelectedRange(NSRange(location: (title.string as NSString).length, length: 0))
                    let expected = title.string + " reopened"
                    type(" reopened")
                    await waitFor { (try? workspace.page(id: pageID))?.title == expected }
                    check((try? workspace.page(id: pageID))?.title == expected, "typing in the reopened main window saves")
                } else {
                    check(false, "the reopened main window shows the page title")
                }
            } else {
                check(false, "the Settings menu item and main window exist for the Settings-only reopen test")
            }
        }

        if TestHost.focusTakenCount > 0 {
            log.append("note macOS made the background app active \(TestHost.focusTakenCount) time(s); it gave focus straight back")
        }
        let skips = log.filter { $0.hasPrefix("skip ") }.count
        let skipped = skips == 0 ? "" : ", \(skips) skipped"
        log.append(failures.isEmpty ? "RESULT pass\(skipped)" : "RESULT fail (\(failures.count)\(skipped))")
        try? log.joined(separator: "\n").write(to: output.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        model.flushNow()
        exit(failures.isEmpty ? 0 : 1)
    }
}

// MARK: - In-app performance budgets

extension SelfTest {
    /// Seconds since this process was started, from the kernel's record of its start time.
    private static func secondsSinceProcessStart() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let start = info.kp_proc.p_starttime
        return Date().timeIntervalSince1970 - (Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }

    private static func residentMegabytes() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
    }

    /// The idle-memory budget: a fresh launch, one 1,000-block page open, nothing else done.
    static func runMemory(model: AppModel, output: URL) async {
        if let page = model.pages.first(where: { $0.title == "One thousand" }) { await model.open(page.id) }
        try? await Task.sleep(for: .seconds(2))
        let megabytes = residentMegabytes()
        let savedWindow = TestHost.savedWindowProblem()
        let ok = savedWindow == nil && megabytes <= 150 && model.editor?.blocks.count == 1_000
        let line = savedWindow.map { "PERF OVER \($0)" } ?? String(format: "PERF %@ memory, fresh launch with a 1,000-block page open: %.1f MB (budget 150)", ok ? "ok  " : "OVER", megabytes)
        try? line.write(to: output.appendingPathComponent("memory.txt"), atomically: true, encoding: .utf8)
        exit(ok ? 0 : 1)
    }

    /// Measures the user-visible budgets inside the running app: launch, opening long pages,
    /// typing and scrolling. Run against a release build (Scripts/perftest.sh).
    static func runPerformance(model: AppModel, output: URL) async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var lines: [String] = []
        var failed = 0
        func record(_ name: String, _ value: Double, unit: String = "ms", budget: Double) {
            let ok = value <= budget
            if !ok { failed += 1 }
            lines.append(String(format: "PERF %@ %@: %.1f %@ (budget %.0f)", ok ? "ok  " : "OVER", name, value, unit, budget))
        }
        func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil } }
        func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
            guard let view else { return nil }
            if let match = view as? T { return match }
            for sub in view.subviews { if let found = find(type, in: sub) { return found } }
            return nil
        }
        func waitFor(_ seconds: Double = 5, _ condition: () -> Bool) async {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { await Task.yield() }
        }
        func controller() -> EditorController? { find(EditorTableView.self, in: window()?.contentView)?.delegate as? EditorController }
        func percentile(_ samples: [Double], _ p: Double) -> Double {
            let sorted = samples.sorted()
            return sorted.isEmpty ? -1 : sorted[Int(Double(sorted.count - 1) * p)]
        }

        // Launch: process start until the first page is on screen.
        await waitFor { model.editor != nil && controller()?.generation == model.editorGeneration }
        window()?.displayIfNeeded()
        record("launch to first page drawn", secondsSinceProcessStart() * 1000, budget: 400)

        guard let workspace = model.workspace else { return }
        func makePage(_ title: String, blocks: Int) -> String {
            let page = try! workspace.createPage(title: title)
            let words = "the quick brown fox jumps over a lazy dog while notes pages blocks and diagrams keep scrolling without a hitch".split(separator: " ")
            let drafts = (0..<blocks).map { i -> Block in
                let type: BlockType = i % 12 == 0 ? .heading2 : i % 5 == 0 ? .bullet : .paragraph
                let count = type == .heading2 ? 4 : 8 + (i * 37) % 60
                return Block(type, (0..<count).map { String(words[(i + $0 * 7) % words.count]) }.joined(separator: " "))
            }
            try! workspace.insertBlocks(pageID: page.id, drafts)
            return page.id
        }
        let small = makePage("Five hundred", blocks: 500)
        let medium = makePage("One thousand", blocks: 1_000)
        let large = makePage("Five thousand", blocks: 5_000)
        await model.reloadPages()

        func timeOpen(_ id: String) async -> Double {
            let start = CACurrentMediaTime()
            await model.open(id)
            await waitFor { controller()?.generation == model.editorGeneration }
            window()?.displayIfNeeded()
            return (CACurrentMediaTime() - start) * 1000
        }
        var open500: [Double] = [], open5000: [Double] = []
        for _ in 0..<6 {
            open500.append(await timeOpen(small))
            open5000.append(await timeOpen(large))
        }
        record("open 500-block page (median of 6)", percentile(open500, 0.5), budget: 50)
        record("open 5,000-block page (median of 6)", percentile(open5000, 0.5), budget: 150)
        record("open 5,000-block page (worst of 6)", open5000.max() ?? -1, budget: 150)

        // Typing in the 5,000-block page: insert, model update, row re-measure, draw.
        if let editorController = controller(), let first = model.editor?.blocks.first(where: { $0.type.hasText }) {
            model.editor?.focus = .init(blockID: first.id, offset: 0)
            model.editor?.onChange?(.rows([0]))
            await waitFor(2) { window()?.firstResponder is BlockTextView }
            _ = editorController
            if let tv = window()?.firstResponder as? BlockTextView {
                var samples: [Double] = []
                for i in 0..<150 {
                    let start = CACurrentMediaTime()
                    tv.insertText(i % 7 == 6 ? " " : "a", replacementRange: tv.selectedRange())
                    window()?.displayIfNeeded()
                    samples.append((CACurrentMediaTime() - start) * 1000)
                }
                record("keystroke to drawn, 5,000-block page (p95)", percentile(samples, 0.95), budget: 8)
            } else {
                lines.append("PERF OVER keystroke: no focused block")
                failed += 1
            }
        }

        // Scrolling: main-thread work per frame while moving 30 pt per frame (3,600 pt/s at 120 Hz).
        if let table = find(EditorTableView.self, in: window()?.contentView), let scroll = table.enclosingScrollView {
            var samples: [Double] = []
            var y: CGFloat = 0
            for _ in 0..<600 {
                y += 30
                let start = CACurrentMediaTime()
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                window()?.displayIfNeeded()
                samples.append((CACurrentMediaTime() - start) * 1000)
            }
            record("scroll frame work, 5,000-block page (p95)", percentile(samples, 0.95), budget: 8.3)
            record("scroll frame work, 5,000-block page (worst)", samples.max() ?? -1, budget: 16.6)
        }

        // Steadiness: a row in the middle of the screen must move by exactly the scroll step, whatever
        // happens to the heights of the rows coming into view. The run loop turns between frames, as it
        // does in the app, so height corrections that are put off to the next turn are included.
        if let table = find(EditorTableView.self, in: window()?.contentView), let scroll = table.enclosingScrollView {
            let clip = scroll.contentView
            func settle() async {
                window()?.displayIfNeeded()
                await Task.yield()
                await Task.yield()
                window()?.displayIfNeeded()
            }
            func jump(to y: CGFloat) async {
                clip.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(clip)
                await settle()
            }
            /// The largest distance the middle row ended a frame away from where the scroll step put it.
            func largestJump(from start: CGFloat, step: CGFloat, frames: Int) async -> Double {
                await jump(to: start)
                var worst = 0.0
                for _ in 0..<frames {
                    let visible = table.rows(in: table.visibleRect)
                    let row = visible.location + visible.length / 2
                    let before = table.rect(ofRow: row).minY - clip.bounds.minY
                    let from = clip.bounds.minY
                    clip.scroll(to: NSPoint(x: 0, y: from + step))
                    scroll.reflectScrolledClipView(clip)
                    await settle()
                    let after = table.rect(ofRow: row).minY - clip.bounds.minY
                    worst = max(worst, Double(abs(after - before + step)))
                }
                return worst
            }
            // Each run starts somewhere the page has not been scrolled through yet.
            let end = table.frame.height
            record("scroll up, rows not shown before: largest jump", await largestJump(from: end - 4_000, step: -30, frames: 300), unit: "pt", budget: 1)
            record("flick up, rows not shown before: largest jump", await largestJump(from: end - 30_000, step: -120, frames: 200), unit: "pt", budget: 1)
            record("flick down, rows not shown before: largest jump", await largestJump(from: end / 2, step: 120, frames: 200), unit: "pt", budget: 1)

            // Changing the width (a window resize, the assistant panel opening) re-measures every row.
            // The top row on screen must stay where it is, and a step must not stall the resize (measuring
            // every row the table asks about on each step took 80 ms).
            if let window = window() {
                await jump(to: end / 3)
                try? await Task.sleep(for: .milliseconds(400)) // rows measured in the background settle first
                let original = window.frame
                let row = table.rows(in: table.visibleRect).location + 1
                let before = table.rect(ofRow: row).minY - clip.bounds.minY
                var steps: [Double] = []
                for k in 0..<60 {
                    var frame = window.frame
                    frame.size.width += k < 30 ? -6 : 6
                    let start = CACurrentMediaTime()
                    window.setFrame(frame, display: true)
                    await settle()
                    steps.append((CACurrentMediaTime() - start) * 1000)
                }
                window.setFrame(original, display: true)
                await settle()
                try? await Task.sleep(for: .milliseconds(600))
                await settle()
                record("width change step work, 5,000-block page (p95)", percentile(steps, 0.95), budget: 33)
                record("width changed and back mid-page: movement of the top row", Double(abs(table.rect(ofRow: row).minY - clip.bounds.minY - before)), unit: "pt", budget: 3)
            }
        }

        // The same steadiness with real scroll-wheel events, as a mouse wheel sends them: each is
        // hit-tested by the window and climbs the responder chain to the scroll view, which does the
        // scrolling itself. (The checks above set the scroll offset directly.) A trackpad cannot be
        // stood in for this way: its events carry gesture phases, and after the first of a gesture the
        // scroll view takes no more of them from the app, so only the first one sent from here moves the page.
        if let window = window(), let table = find(EditorTableView.self, in: window.contentView), let scroll = table.enclosingScrollView {
            let clip = scroll.contentView
            /// Turns the wheel once per frame and follows a row on screen through it. Every turn must
            /// move that row by the turn's own distance. Returns the largest miss and the distances.
            func wheel(from start: CGFloat, turns: [CGFloat]) async -> (jump: Double, sent: Double, moved: Double) {
                clip.scroll(to: NSPoint(x: 0, y: start))
                scroll.reflectScrolledClipView(clip)
                window.displayIfNeeded()
                try? await Task.sleep(for: .milliseconds(300)) // rows measured in the background settle first
                func middleRow() -> (row: Int, offset: CGFloat) {
                    let visible = table.rows(in: table.visibleRect)
                    let row = visible.location + visible.length / 2
                    return (row, table.rect(ofRow: row).minY - clip.bounds.minY)
                }
                var followed = middleRow()
                var worst = 0.0, sent = 0.0, moved = 0.0
                for turn in turns {
                    guard let event = TestHost.wheelEvent(over: scroll, deltaY: turn) else { continue }
                    window.sendEvent(event)
                    window.displayIfNeeded()
                    await Task.yield()
                    await Task.yield()
                    window.displayIfNeeded()
                    let offset = table.rect(ofRow: followed.row).minY - clip.bounds.minY
                    worst = max(worst, Double(abs(offset - followed.offset - turn)))
                    sent += Double(turn)
                    moved += Double(offset - followed.offset)
                    followed = middleRow()
                }
                return (worst, sent, moved)
            }
            // Upwards (a positive turn): slowly, then fast.
            let turns = [CGFloat](repeating: 30, count: 150) + [CGFloat](repeating: 120, count: 100)
            let start = table.frame.height * 0.8
            let first = await wheel(from: start, turns: turns)
            if abs(first.moved) < 1 {
                failed += 1
                lines.append("PERF OVER wheel events did not scroll the page")
            } else {
                record("wheel up, rows not shown before: largest jump", first.jump, unit: "pt", budget: 1)
                // The same turns over the same rows, now all measured: what steady looks like.
                let again = await wheel(from: start, turns: turns)
                record("wheel up, same rows again: largest jump", again.jump, unit: "pt", budget: 1)
                lines.append(String(format: "PERF info wheel turned %.0f pt; the page moved %.0f pt, then %.0f pt", first.sent, first.moved, again.moved))
            }
        }

        if let problem = TestHost.savedWindowProblem() {
            lines.append("PERF OVER \(problem)")
            failed += 1
        }
        lines.append(String(format: "PERF info memory at the end of this stress run: %.1f MB", residentMegabytes()))
        _ = medium // measured separately, in a fresh launch (runMemory)

        lines.append(failed == 0 ? "RESULT pass" : "RESULT fail (\(failed))")
        try? lines.joined(separator: "\n").write(to: output.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        model.flushNow()
        exit(failed == 0 ? 0 : 1)
    }
}

private final class ControllableProbeProvider: AIProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private var handler: @Sendable (Int) async -> AIProviderStatus?

    init(_ handler: @escaping @Sendable (Int) async -> AIProviderStatus?) {
        self.handler = handler
    }

    var calls: Int {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func setHandler(_ handler: @escaping @Sendable (Int) async -> AIProviderStatus?) {
        lock.lock(); self.handler = handler; lock.unlock()
    }

    private func nextCall() -> (Int, @Sendable (Int) async -> AIProviderStatus?) {
        lock.lock(); defer { lock.unlock() }
        _calls += 1
        return (_calls, handler)
    }

    func status() async -> AIProviderStatus { await probeStatus() ?? .signedOut }

    func probeStatus() async -> AIProviderStatus? {
        let (call, current) = nextCall()
        return await current(call)
    }

    func run(_ request: AIRequest) -> AsyncStream<AIEvent> {
        AsyncStream { $0.finish() }
    }
}

/// Counts the edits a text view reports to its delegate.
@MainActor
private final class EditCounter: NSObject, NSTextViewDelegate {
    var edits = 0
    func textDidChange(_ notification: Notification) { edits += 1 }
}
#endif
