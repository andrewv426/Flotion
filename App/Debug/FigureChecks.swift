#if DEBUG || SELFTEST
import AppKit
import FlotionCore
import WebKit

/// Extension point for per-form checks (owned by P4–P11).
protocol FormFigureCheck {
    static var formName: String { get }
    static func extraChecks(scene: FlowScene) -> [String]
}

/// Shared headless verification harness for interactive Flow figures.
/// Loads each source in the real sandboxed `WKWebView` and drives checks 1–8 from PLAN.md section 6.
@MainActor
enum FigureChecks {
    static let registeredForms: [FormFigureCheck.Type] = [
        SequenceChecks.self,
        PlotChecks.self,
        PlotBarsChecks.self,
        PlotRadarChecks.self,
        PlotQuadrantChecks.self,
        PlotPieChecks.self,
        CellsChecks.self,
        CellsTreemapChecks.self,
        LanesChecks.self,
        LanesGitChecks.self,
        FlowMindChecks.self,
        FlowSankeyChecks.self,
        SetsChecks.self,
    ]

    /// Runs the harness against a `.flow` file or folder of `.flow` files (plus docs/flow.md if a markdown file is passed).
    static func run(input: String) async -> Int32 {
        let fm = FileManager.default
        let inputs = input.split(separator: ",").map(String.init)
        var sources: [(name: String, source: String)] = []

        for raw in inputs {
            let url = URL(fileURLWithPath: raw)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                fputs("checks: input not found: \(raw)\n", stderr)
                return 1
            }
            if isDir.boolValue {
                let entries = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                for file in entries.filter({ $0.pathExtension == "flow" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    if let src = try? String(contentsOf: file, encoding: .utf8) {
                        sources.append((file.deletingPathExtension().lastPathComponent, src))
                    }
                }
            } else if url.pathExtension == "md" {
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    let blocks = extractFlowBlocks(from: text, prefix: url.deletingPathExtension().lastPathComponent)
                    sources.append(contentsOf: blocks)
                }
            } else if let src = try? String(contentsOf: url, encoding: .utf8) {
                sources.append((url.deletingPathExtension().lastPathComponent, src))
            }
        }

        guard !sources.isEmpty else {
            fputs("checks: no flow sources found in \(input)\n", stderr)
            return 1
        }

        let rules = await withCheckedContinuation { continuation in
            DiagramSandbox.prepare { continuation.resume(returning: $0) }
        }
        let web = DiagramSandbox.makeWebView(rules: rules)
        let win = NSWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 800, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        win.isRestorable = false
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.contentView = web
        win.orderBack(nil)

        var passed = 0, failed = 0, skipped = 0
        func record(_ ok: Bool, _ label: String, detail: String = "") {
            if ok {
                passed += 1
            } else {
                failed += 1
                print("FAIL \(label)\(detail.isEmpty ? "" : ": \(detail)")")
            }
        }

        for (name, source) in sources {
            let scene: FlowScene
            do {
                scene = try FlowScene(source: source)
            } catch {
                record(false, "[\(name)] parse", detail: error.localizedDescription)
                continue
            }
            guard let lens = scene.lens else {
                skipped += 1
                print("skip [\(name)] no lens yet (non-flow form)")
                continue
            }

            let html = DiagramTemplate.flowDocument(scene)
            let fullWidth = max(708.0, scene.w)
            var loadSeq = 0

            func evalJS(_ script: String) async -> (value: Any?, error: String?) {
                do {
                    let value = try await web.evaluateJavaScript(script)
                    return (value, nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }

            func load(width: Double, injectHeldClock: Bool = false) async -> Bool {
                loadSeq += 1
                let mySeq = loadSeq
                let totalW = width + 2 * DiagramTemplate.flowBleed
                let height = max(40, scene.displayHeight(forWidth: width))
                win.setContentSize(NSSize(width: totalW, height: height))
                web.frame = NSRect(x: 0, y: 0, width: totalW, height: height)
                let sentinel = "window.__flotionLoadSeq = \(mySeq);"
                let prefix = injectHeldClock ? sentinel + "\n" + heldClockScript + "\n" : sentinel + "\n"
                let doc: String
                if let range = html.range(of: "<script>") {
                    doc = html.replacingCharacters(in: range, with: "<script>\(prefix)")
                } else {
                    doc = html
                }
                web.loadHTMLString(doc, baseURL: nil)
                for _ in 0..<250 {
                    if (try? await web.evaluateJavaScript("window.__flotionLoadSeq === \(mySeq) && !!window.flotion && !!document.getElementById('stage')") as? Bool) == true {
                        return true
                    }
                    try? await Task.sleep(for: .milliseconds(15))
                }
                return false
            }

            guard await load(width: fullWidth) else {
                record(false, "[\(name)] load", detail: "timed out loading player")
                continue
            }

            // Check 1: every active part can be hit where drawn and is >= 24 x 24 pt at full size.
            let c1 = try? await web.evaluateJavaScript("""
                (() => {
                  const errors = [];
                  const hits = [...document.querySelectorAll('.lens-hit')];
                  for (let s = 0; s < window.flotion.count; s++) {
                    document.getElementById('stage').classList.add('no-anim');
                    window.flotion.go(s);
                    document.getAnimations().forEach(a => a.finish());
                    document.getElementById('stage').getBoundingClientRect();
                    document.getElementById('stage').classList.remove('no-anim');
                    for (const h of hits) {
                      if (h.classList.contains('off')) continue;
                      const key = h.getAttribute('data-k');
                      const r = h.getBoundingClientRect();
                      if (r.width < 23.5 || r.height < 23.5) {
                        errors.push(`step ${s} ${key}: target ${r.width.toFixed(1)}x${r.height.toFixed(1)} < 24x24`);
                      }
                      const samples = [
                        [r.left + r.width / 2, r.top + r.height / 2],
                        [r.left + r.width / 2, r.top + Math.min(12, r.height / 2)],
                        [r.left + r.width * 0.25, r.top + r.height * 0.5],
                        [r.left + r.width * 0.75, r.top + r.height * 0.5],
                        [r.left + r.width * 0.5, r.top + Math.max(4, r.height - 10)],
                      ];
                      let found = false;
                      for (const [px, py] of samples) {
                        const top = document.elementFromPoint(px, py);
                        if (top === h || h.contains(top)) { found = true; break; }
                      }
                      if (!found) {
                        errors.push(`step ${s} ${key}: not hittable at (${Math.round(r.left + r.width/2)}, ${Math.round(r.top + r.height/2)})`);
                      }
                    }
                  }
                  return errors;
                })()
                """) as? [String]
            record(c1?.isEmpty == true, "[\(name)] check 1 (hit targets >= 24x24)", detail: c1?.prefix(3).joined(separator: "; ") ?? "js error")

            // Check 2: pointing gives an answer without undefined, NaN, or empty lead.
            let c2 = try? await web.evaluateJavaScript("""
                (() => {
                  const errors = [];
                  const hits = [...document.querySelectorAll('.lens-hit')];
                  for (let s = 0; s < window.flotion.count; s++) {
                    document.getElementById('stage').classList.add('no-anim');
                    window.flotion.go(s);
                    document.getAnimations().forEach(a => a.finish());
                    document.getElementById('stage').getBoundingClientRect();
                    document.getElementById('stage').classList.remove('no-anim');
                    for (const h of hits) {
                      if (h.classList.contains('off')) continue;
                      const key = h.getAttribute('data-k');
                      if (!window.flotion.point(key)) {
                        errors.push(`step ${s} ${key}: point() returned false`);
                        continue;
                      }
                      const st = window.flotion.state();
                      if (!st.lead || !st.lead.trim()) errors.push(`step ${s} ${key}: empty lead`);
                      for (const field of [st.lead || '', st.body || '']) {
                        if (/\\bundefined\\b|\\bNaN\\b/.test(field)) errors.push(`step ${s} ${key}: bad text "${field}"`);
                      }
                      const isStepped = !document.getElementById('fig').classList.contains('static');
                      const leadEl = document.getElementById(isStepped ? 'step-ans-lead' : 'ans-lead');
                      const bodyEl = document.getElementById(isStepped ? 'step-ans-body' : 'ans-body');
                      if (leadEl && leadEl.textContent !== st.lead) errors.push(`step ${s} ${key}: DOM lead mismatch`);
                      if (bodyEl && bodyEl.textContent !== st.body) errors.push(`step ${s} ${key}: DOM body mismatch`);
                      window.flotion.release();
                    }
                  }
                  return errors;
                })()
                """) as? [String]
            record(c2?.isEmpty == true, "[\(name)] check 2 (answers valid)", detail: c2?.prefix(3).joined(separator: "; ") ?? "js error")

            // Check 3: after letting go, the drawing's markup is identical to before (fresh load so prior checks cannot mask a leak).
            guard await load(width: fullWidth) else {
                record(false, "[\(name)] check 3 (load)")
                continue
            }
            let c3 = try? await web.evaluateJavaScript("""
                (() => {
                  const errors = [];
                  const stage = document.getElementById('stage');
                  const hits = [...document.querySelectorAll('.lens-hit')];
                  for (let s = 0; s < window.flotion.count; s++) {
                    stage.classList.add('no-anim');
                    window.flotion.go(s);
                    document.getAnimations().forEach(a => a.finish());
                    stage.getBoundingClientRect();
                    stage.classList.remove('no-anim');
                    const active = hits.filter(h => !h.classList.contains('off'));
                    const sample = active.length > 20 ? active.slice(0, 10).concat(active.slice(-10)) : active;
                    const before = stage.outerHTML;
                    for (const h of sample) {
                      const key = h.getAttribute('data-k');
                      window.flotion.point(key);
                      if (!stage.hasAttribute('data-lens-on')) {
                        errors.push(`step ${s} ${key}: pointing did not set data-lens-on`);
                      }
                      window.flotion.release();
                      const after = stage.outerHTML;
                      if (after !== before) {
                        let i = 0;
                        while (i < before.length && i < after.length && before[i] === after[i]) i++;
                        errors.push(`step ${s} ${key}: markup differs at ${i}: "${before.slice(Math.max(0,i-15), i+25)}" vs "${after.slice(Math.max(0,i-15), i+25)}"`);
                        break;
                      }
                    }
                  }
                  return errors;
                })()
                """) as? [String]
            record(c3?.isEmpty == true, "[\(name)] check 3 (release restores exact markup)", detail: c3?.prefix(2).joined(separator: "; ") ?? "js error")

            // Check 4: click keeps; second click, empty space and Esc each let go.
            let c4 = try? await web.evaluateJavaScript("""
                (() => {
                  const fig = document.getElementById('fig');
                  const hit = [...document.querySelectorAll('.lens-hit')].find(h => !h.classList.contains('off'));
                  if (!hit) return ['no active part'];
                  const key = hit.getAttribute('data-k');
                  const errors = [];
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  let st = window.flotion.state();
                  if (st.kind !== 'kept' || !st.keys?.includes(key)) errors.push('click did not keep: ' + JSON.stringify(st));
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  st = window.flotion.state();
                  if (st.kind !== 'rest') errors.push('second click did not release: ' + JSON.stringify(st));
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  fig.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  st = window.flotion.state();
                  if (st.kind !== 'rest') errors.push('empty space click did not release: ' + JSON.stringify(st));
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
                  st = window.flotion.state();
                  if (st.kind !== 'rest') errors.push('Escape did not release: ' + JSON.stringify(st));
                  return errors;
                })()
                """) as? [String]
            record(c4?.isEmpty == true, "[\(name)] check 4 (click keeps & releases)", detail: c4?.joined(separator: "; ") ?? "js error")

            // Check 5: answer and hint fit their reserved lines at 708 and 390, nothing cut off.
            var c5Errors: [String] = []
            for width in [708.0, 390.0] {
                guard await load(width: width) else {
                    c5Errors.append("w=\(Int(width)): load timed out")
                    continue
                }
                let errs = try? await web.evaluateJavaScript("""
                    (() => {
                      const errors = [];
                      const isStepped = !document.getElementById('fig').classList.contains('static');
                      const checkFits = label => {
                        if (document.documentElement.scrollHeight > window.innerHeight + 1) {
                          const st = document.getElementById('stage').getBoundingClientRect();
                          const sr = document.querySelector('.strip')?.getBoundingClientRect();
                          const fr = document.getElementById('foot')?.getBoundingClientRect();
                          errors.push(`${label}: scrollHeight ${document.documentElement.scrollHeight} > innerHeight ${window.innerHeight} (stage=${st.height.toFixed(1)}, strip=${sr?.height.toFixed(1) ?? 0}, foot=${fr?.height.toFixed(1) ?? 0})`);
                        }
                        const box = document.getElementById(isStepped ? 'step-ans' : 'ans');
                        if (box && !box.hidden) {
                          const r = box.getBoundingClientRect();
                          if (r.bottom > window.innerHeight + 2) {
                            errors.push(`${label}: answer bottom ${Math.round(r.bottom)} > ${window.innerHeight}`);
                          }
                        }
                      };
                      // Trigger hint on still figures via pointerenter.
                      if (!isStepped) {
                        document.getElementById('fig').dispatchEvent(new Event('pointerenter'));
                        checkFits('hint');
                        document.getElementById('fig').dispatchEvent(new Event('pointerleave'));
                      } else {
                        checkFits('rest');
                      }
                      const hits = [...document.querySelectorAll('.lens-hit')];
                      for (let s = 0; s < window.flotion.count; s++) {
                        document.getElementById('stage').classList.add('no-anim');
                        window.flotion.go(s);
                        document.getAnimations().forEach(a => a.finish());
                        document.getElementById('stage').getBoundingClientRect();
                        document.getElementById('stage').classList.remove('no-anim');
                        for (const h of hits) {
                          if (h.classList.contains('off')) continue;
                          const key = h.getAttribute('data-k');
                          window.flotion.point(key);
                          checkFits(`step ${s} ${key}`);
                          window.flotion.release();
                        }
                      }
                      return errors;
                    })()
                    """) as? [String]
                if let errs {
                    c5Errors.append(contentsOf: errs.map { "w=\(Int(width)) \($0)" })
                } else {
                    c5Errors.append("w=\(Int(width)): js error")
                }
            }
            record(c5Errors.isEmpty, "[\(name)] check 5 (fit at 708 & 390)", detail: c5Errors.prefix(3).joined(separator: "; "))

            // Check 6: untouched for 2 s on held clock, nothing changes.
            guard await load(width: 708, injectHeldClock: true) else {
                record(false, "[\(name)] check 6 (held clock load)")
                continue
            }
            let c6Res = await evalJS("""
                (() => {
                  const fig = document.getElementById('fig');
                  const before = fig.outerHTML;
                  window.heldClock.advance(2000);
                  const after = fig.outerHTML;
                  return after === before ? [] : ['DOM changed while untouched for 2000ms'];
                })()
                """)
            if let err = c6Res.error {
                record(false, "[\(name)] check 6 (still for 2 s)", detail: err)
            } else {
                let c6 = c6Res.value as? [String]
                record(c6?.isEmpty == true, "[\(name)] check 6 (still for 2 s)", detail: c6?.joined(separator: "; ") ?? "unexpected result")
            }

            // Check 7: changing step while pointing leaves the new step exact.
            if scene.stepped && scene.steps.count >= 2 {
                guard await load(width: fullWidth, injectHeldClock: true) else {
                    record(false, "[\(name)] check 7 (load)")
                    continue
                }
                let c7Res = await evalJS("""
                    (() => {
                      const stage = document.getElementById('stage');
                      const fig = document.getElementById('fig');
                      const cap = document.getElementById('caption');
                      const settle = s => {
                        stage.classList.add('no-anim');
                        window.flotion.go(s);
                        window.heldClock.advance(2500);
                        document.getAnimations().forEach(a => a.finish());
                        stage.getBoundingClientRect();
                        stage.classList.remove('no-anim');
                      };
                      settle(1);
                      const cleanHTML = stage.outerHTML;
                      const cleanCap = cap.textContent;
                      settle(0);
                      const hit = [...document.querySelectorAll('.lens-hit')].find(h => !h.classList.contains('off'));
                      if (!hit) return ['no active part on step 0'];
                      window.flotion.point(hit.getAttribute('data-k'));
                      if (!stage.hasAttribute('data-lens-on')) return ['point did not light step 0'];
                      stage.classList.add('no-anim');
                      window.flotion.go(1);
                      const errors = [];
                      if (window.flotion.state().kind !== 'rest') errors.push('state not rest immediately after step change');
                      if (stage.hasAttribute('data-lens-on')) errors.push('data-lens-on remained immediately after step change');
                      if (fig.classList.contains('lens-showing')) errors.push('lens-showing remained immediately after step change');
                      window.heldClock.advance(2500);
                      document.getAnimations().forEach(a => a.finish());
                      stage.getBoundingClientRect();
                      stage.classList.remove('no-anim');
                      const afterHTML = stage.outerHTML;
                      if (afterHTML !== cleanHTML) {
                        let i = 0;
                        while (i < cleanHTML.length && i < afterHTML.length && cleanHTML[i] === afterHTML[i]) i++;
                        errors.push(`step 1 markup mismatch at ${i}: "${cleanHTML.slice(Math.max(0,i-20), i+40)}" vs "${afterHTML.slice(Math.max(0,i-20), i+40)}"`);
                      }
                      if (cap.textContent !== cleanCap) errors.push('step 1 caption mismatch');
                      return errors;
                    })()
                    """)
                if let err = c7Res.error {
                    record(false, "[\(name)] check 7 (step change while pointing)", detail: err)
                } else {
                    let c7 = c7Res.value as? [String]
                    record(c7?.isEmpty == true, "[\(name)] check 7 (step change while pointing)", detail: c7?.joined(separator: "; ") ?? "unexpected result")
                }
            }

            // Check 8: play frames match with Reduce Motion on and off (implemented in P3).
            if lens.walk == nil {
                skipped += 1
            }

            _ = lens
        }

        // Script timing budget: 80 nodes and 200 arrows, <= 4 ms per point change.
        let perfOK = await runPointPerfBudget(web: web, win: win)
        record(perfOK.ok, "[perf] 80 nodes / 200 arrows point <= 4 ms", detail: perfOK.detail)

        print("CHECKS: \(passed) passed, \(failed) failed, \(skipped) skipped")
        return failed == 0 ? 0 : 1
    }

    private static func runPointPerfBudget(web: WKWebView, win: NSWindow) async -> (ok: Bool, detail: String) {
        var lines = ["flow right"]
        for i in 0..<80 { lines.append("n\(i): Node \(i)") }
        var added = 0
        for layer in 0..<7 {
            let start = layer * 10
            let next = (layer + 1) * 10
            for i in start..<(start + 10) {
                for j in next..<min(80, next + 10) {
                    if added >= 200 { break }
                    if (i + j) % 3 == 0 {
                        lines.append("n\(i) -> n\(j): e\(added)")
                        added += 1
                    }
                }
            }
        }
        var i = 0
        while added < 200 {
            let a = i % 70
            let b = a + 1 + (i % (79 - a))
            lines.append("n\(a) -> n\(b): x\(added)")
            added += 1
            i += 1
        }
        guard let scene = try? FlowScene(source: lines.joined(separator: "\n")) else {
            return (false, "could not build 80/200 scene")
        }
        let html = DiagramTemplate.flowDocument(scene)
        let sentinel = "window.__flotionLoadSeq = 80200;"
        let doc = html.range(of: "<script>").map { html.replacingCharacters(in: $0, with: "<script>\(sentinel)\n") } ?? html
        let w = max(708.0, scene.w)
        win.setContentSize(NSSize(width: w + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: w))))
        web.frame = NSRect(x: 0, y: 0, width: w + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: w)))
        web.loadHTMLString(doc, baseURL: nil)
        for _ in 0..<250 {
            if (try? await web.evaluateJavaScript("window.__flotionLoadSeq === 80200 && !!window.flotion") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard let stats = try? await web.evaluateJavaScript("""
            (() => {
              const keys = [...document.querySelectorAll('.lens-hit')].filter(h => h.getAttribute('data-k').startsWith('n:')).map(h => h.getAttribute('data-k')).slice(0, 20);
              const times = [];
              for (const k of keys) {
                const t0 = performance.now();
                window.flotion.point(k);
                const t1 = performance.now();
                times.push(t1 - t0);
                window.flotion.release();
              }
              times.sort((a, b) => a - b);
              return { max: times[times.length - 1] || 0, p50: times[Math.floor(times.length / 2)] || 0, count: keys.length };
            })()
            """) as? [String: Double] else {
            return (false, "js timing failed")
        }
        let maxMs = stats["max"] ?? 999
        let p50Ms = stats["p50"] ?? 999
        let msg = String(format: "p50=%.2f ms, max=%.2f ms", p50Ms, maxMs)
        print("PERF figure-point-80x200: \(msg) (budget <= 4.00 ms)")
        return (maxMs <= 4.0, msg)
    }

    /// Extracts fenced `flow` code blocks from markdown docs (like `docs/flow.md`).
    private static func extractFlowBlocks(from markdown: String, prefix: String) -> [(name: String, source: String)] {
        var out: [(String, String)] = []
        let lines = markdown.components(separatedBy: .newlines)
        var inBlock = false
        var current: [String] = []
        var idx = 0
        for line in lines {
            if !inBlock {
                if line.trimmingCharacters(in: .whitespaces) == "```flow" {
                    inBlock = true
                    current = []
                }
            } else {
                if line.trimmingCharacters(in: .whitespaces) == "```" {
                    inBlock = false
                    idx += 1
                    out.append(("\(prefix)-\(idx)", current.joined(separator: "\n")))
                } else {
                    current.append(line)
                }
            }
        }
        return out
    }

    private static let heldClockScript = """
        window.heldClock = (() => {
          let now = 0, frames = [], timers = [], nextId = 1;
          const starts = new Map();
          performance.now = () => now;
          window.requestAnimationFrame = f => { frames.push(f); return nextId++; };
          window.setTimeout = (fn, ms = 0) => { const id = nextId++; timers.push({ id, fn, at: now + ms }); return id; };
          window.clearTimeout = id => { timers = timers.filter(t => t.id !== id); };
          const place = () => {
            for (const a of document.getAnimations()) {
              if (!starts.has(a)) { a.pause(); starts.set(a, now); }
              const t = now - starts.get(a);
              if (t >= a.effect.getComputedTiming().endTime) a.finish(); else a.currentTime = t;
            }
          };
          return {
            advance(time) {
              const end = now + time;
              while (now < end) {
                now = Math.min(now + 1000 / 60, end);
                const dueTimers = timers.filter(t => t.at <= now);
                timers = timers.filter(t => t.at > now);
                dueTimers.forEach(t => t.fn());
                const dueFrames = frames;
                frames = [];
                dueFrames.forEach(f => f(now));
                place();
              }
            },
          };
        })();
        """
}
#endif
