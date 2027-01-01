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

    /// Runs the harness against `.flow` files, folders of `.flow` files, or markdown docs.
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
                    sources.append(contentsOf: extractFlowBlocks(from: text, prefix: url.deletingPathExtension().lastPathComponent))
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

        func evalJS(_ script: String) async -> (value: Any?, error: String?) {
            do {
                return (try await web.evaluateJavaScript(script), nil)
            } catch {
                return (nil, error.localizedDescription)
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

            func load(width: Double, injectHeldClock: Bool = false) async -> Bool {
                loadSeq += 1
                let mySeq = loadSeq
                let totalW = width + 2 * DiagramTemplate.flowBleed
                let height = max(40, scene.displayHeight(forWidth: width))
                win.setContentSize(NSSize(width: totalW, height: height))
                web.frame = NSRect(x: 0, y: 0, width: totalW, height: height)
                let prefix = "window.__flotionLoadSeq = \(mySeq);\n" + (injectHeldClock ? heldClockScript + "\n" : "")
                let doc = html.range(of: "<script>").map { html.replacingCharacters(in: $0, with: "<script>\(prefix)") } ?? html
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

            // Check 1: >= 24 x 24 at full size and majority of sample points (>= 3 of 5) hit the target directly.
            let tableNodeIndices = Set(scene.nodes.enumerated().compactMap { $0.element.kind == "table" ? $0.offset : nil })
            let tableKeys = Set(lens.parts.compactMap { part -> String? in
                if case .node(let idx) = part.own.first, tableNodeIndices.contains(idx) { return part.key }
                return nil
            })
            let tableKeysJSON = (try? String(data: JSONEncoder().encode(Array(tableKeys)), encoding: .utf8)) ?? "[]"
            let c1 = try? await web.evaluateJavaScript("""
                (() => {
                  const errors = [];
                  const tableKeys = new Set(\(tableKeysJSON));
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
                      const sampleH = tableKeys.has(key) ? Math.min(28, r.height) : r.height;
                      const coords = [
                        [0.5, 0.5], [0.25, 0.3], [0.75, 0.3], [0.25, 0.7], [0.75, 0.7],
                      ];
                      let hitCount = 0;
                      for (const [fx, fy] of coords) {
                        const top = document.elementFromPoint(r.left + r.width * fx, r.top + sampleH * fy);
                        if (top === h || h.contains(top)) hitCount++;
                      }
                      if (hitCount < 3) {
                        errors.push(`step ${s} ${key}: only ${hitCount}/5 sample points hittable`);
                      }
                    }
                  }
                  return errors;
                })()
                """) as? [String]
            record(c1?.isEmpty == true, "[\(name)] check 1 (hit targets >= 24x24, >=3/5 hittable)", detail: c1?.prefix(3).joined(separator: "; ") ?? "js error")

            // Check 2: pointing gives an answer without undefined, NaN, or empty lead, and updates aria-label.
            let c2 = try? await web.evaluateJavaScript("""
                (() => {
                  const errors = [];
                  const hits = [...document.querySelectorAll('.lens-hit')];
                  const isStepped = !document.getElementById('fig').classList.contains('static');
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
                      if (h.getAttribute('aria-label') !== st.lead) errors.push(`step ${s} ${key}: aria-label mismatch "${h.getAttribute('aria-label')}" vs "${st.lead}"`);
                      for (const field of [st.lead || '', st.body || '']) {
                        if (/\\bundefined\\b|\\bNaN\\b/.test(field)) errors.push(`step ${s} ${key}: bad text "${field}"`);
                      }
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
            record(c2?.isEmpty == true, "[\(name)] check 2 (answers valid & aria-label synced)", detail: c2?.prefix(3).joined(separator: "; ") ?? "js error")

            // Check 3: fresh load so prior checks cannot mask a leak; release restores exact markup including aria-pressed.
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

            // Check 4: click keeps (aria-pressed=true), second click / empty space / Esc release (aria-pressed=false),
            // mouse-click keeps ArrowRight/Left on steps, and post-scroll pointermove restores hint on still figures.
            let c4 = try? await web.evaluateJavaScript("""
                (() => {
                  const fig = document.getElementById('fig');
                  const isStepped = !fig.classList.contains('static');
                  if (isStepped) window.flotion.go(0);
                  const hit = [...document.querySelectorAll('.lens-hit')].find(h => !h.classList.contains('off'));
                  if (!hit) return ['no active part'];
                  const key = hit.getAttribute('data-k');
                  const errors = [];
                  hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  let st = window.flotion.state();
                  if (st.kind !== 'kept' || !st.keys?.includes(key)) errors.push('click did not keep: ' + JSON.stringify(st));
                  if (hit.getAttribute('aria-pressed') !== 'true') errors.push('kept part missing aria-pressed=true');
                  if (isStepped && window.flotion.count >= 2) {
                    const target = document.activeElement || fig;
                    target.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
                    if (window.flotion.index() !== 1) errors.push('ArrowRight after mouse click did not advance step');
                    target.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true, cancelable: true }));
                    if (window.flotion.index() !== 0) errors.push('ArrowLeft after mouse click did not go back');
                    target.dispatchEvent(new KeyboardEvent('keydown', { key: ' ', bubbles: true, cancelable: true }));
                    if (window.flotion.state().kind !== 'playing') errors.push('Space after mouse click did not start play');
                    document.getElementById('play').click();
                    hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
                    hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  }
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  st = window.flotion.state();
                  if (st.kind !== 'rest') errors.push('second click did not release: ' + JSON.stringify(st));
                  if (hit.getAttribute('aria-pressed') !== 'false') errors.push('released part kept aria-pressed=true');
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  fig.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  if (window.flotion.state().kind !== 'rest') errors.push('empty space click did not release');
                  hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
                  if (window.flotion.state().kind !== 'rest') errors.push('Escape did not release');
                  // After Esc, a pointermove over the same part stays unlit until leaving or pointing elsewhere.
                  hit.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
                  if (window.flotion.state().kind !== 'rest') errors.push('pointermove on same part right after Esc re-lit it: ' + JSON.stringify(window.flotion.state()));
                  stage.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
                  hit.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
                  if (window.flotion.state().kind !== 'pointing') errors.push('moving off and back on after Esc did not re-light');
                  hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  if (window.flotion.state().kind !== 'kept') errors.push('clicking after Esc did not keep at once');
                  fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
                  // Clicking directly after Esc (before moving off) also keeps at once.
                  hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
                  hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  if (window.flotion.state().kind !== 'kept') errors.push('immediate click on dismissed part after Esc did not keep');
                  fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
                  // Tab / focusin on the dismissed part still lights immediately.
                  hit.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
                  if (window.flotion.state().kind !== 'pointing') errors.push('focusin on dismissed part after Esc did not light');
                  fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
                  // Scroll clears dismissed part so pointermove lights it again.
                  window.flotion.onScroll();
                  hit.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
                  if (window.flotion.state().kind !== 'pointing') errors.push('pointermove after Esc + scroll did not light');
                  fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
                  if (!isStepped) {
                    fig.dispatchEvent(new Event('pointerenter'));
                    window.flotion.onScroll();
                    if (window.flotion.state().hint) errors.push('scroll did not clear hint');
                    fig.dispatchEvent(new MouseEvent('pointermove', { bubbles: true }));
                    if (!window.flotion.state().hint) errors.push('pointermove after scroll did not restore hint');
                    fig.dispatchEvent(new Event('pointerleave'));
                  }
                  return errors;
                })()
                """) as? [String]
            record(c4?.isEmpty == true, "[\(name)] check 4 (keep, release, aria-pressed, keys, hint)", detail: c4?.joined(separator: "; ") ?? "js error")

            // Check 5: answer and hint fit reserved lines at 708, 390, and 300; <= 2 lines at 390.
            var c5Errors: [String] = []
            for width in [708.0, 390.0, 300.0] {
                guard await load(width: width) else {
                    c5Errors.append("w=\(Int(width)): load timed out")
                    continue
                }
                let checkTwoLines = width == 390.0 ? "true" : "false"
                let errs = try? await web.evaluateJavaScript("""
                    (() => {
                      const errors = [];
                      const isStepped = !document.getElementById('fig').classList.contains('static');
                      const checkFits = label => {
                        if (document.documentElement.scrollHeight > window.innerHeight + 1) {
                          errors.push(`${label}: scrollHeight ${document.documentElement.scrollHeight} > innerHeight ${window.innerHeight}`);
                        }
                        const box = document.getElementById(isStepped ? 'step-ans' : 'ans');
                        if (box && !box.hidden) {
                          const r = box.getBoundingClientRect();
                          if (r.bottom > window.innerHeight + 2) {
                            errors.push(`${label}: answer bottom ${Math.round(r.bottom)} > ${window.innerHeight}`);
                          }
                          if (\(checkTwoLines) && r.height > 2 * 21 + 4) {
                            errors.push(`${label}: answer exceeded 2 lines (${r.height.toFixed(1)} pt)`);
                          }
                        }
                      };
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
            record(c5Errors.isEmpty, "[\(name)] check 5 (fit at 708/390/300 & <=2 lines at 390)", detail: c5Errors.prefix(3).joined(separator: "; "))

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
                  return fig.outerHTML === before ? [] : ['DOM changed while untouched for 2000ms'];
                })()
                """)
            if let err = c6Res.error {
                record(false, "[\(name)] check 6 (still for 2 s)", detail: err)
            } else {
                let c6 = c6Res.value as? [String]
                record(c6?.isEmpty == true, "[\(name)] check 6 (still for 2 s)", detail: c6?.joined(separator: "; ") ?? "unexpected result")
            }

            // Check 7: step change while pointing, while kept, stepping back, and autoplay coordination.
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
                      const playBtn = document.getElementById('play');
                      const settle = s => {
                        stage.classList.add('no-anim');
                        window.flotion.go(s);
                        window.heldClock.advance(2500);
                        document.getAnimations().forEach(a => a.finish());
                        stage.getBoundingClientRect();
                        stage.classList.remove('no-anim');
                      };
                      const errors = [];
                      settle(1);
                      const clean1 = stage.outerHTML;
                      const cleanCap1 = cap.textContent;
                      settle(0);
                      const clean0 = stage.outerHTML;
                      const hit0 = [...document.querySelectorAll('.lens-hit')].find(h => !h.classList.contains('off'));
                      if (!hit0) return ['no active part on step 0'];
                      const k0 = hit0.getAttribute('data-k');

                      // Step forward while pointing.
                      window.flotion.point(k0);
                      if (!stage.hasAttribute('data-lens-on')) return ['point did not light step 0'];
                      stage.classList.add('no-anim');
                      window.flotion.go(1);
                      if (window.flotion.state().kind !== 'rest') errors.push('state not rest after step change while pointing');
                      if (stage.hasAttribute('data-lens-on')) errors.push('data-lens-on remained after step change while pointing');
                      if (fig.classList.contains('lens-showing')) errors.push('lens-showing remained after step change while pointing');
                      window.heldClock.advance(2500);
                      document.getAnimations().forEach(a => a.finish());
                      stage.classList.remove('no-anim');
                      if (stage.outerHTML !== clean1) errors.push('step 1 markup mismatch after step change while pointing');
                      if (cap.textContent !== cleanCap1) errors.push('step 1 caption mismatch');

                      // Step forward while kept.
                      settle(0);
                      window.flotion.pick(k0);
                      if (window.flotion.state().kind !== 'kept') errors.push('pick did not keep step 0');
                      stage.classList.add('no-anim');
                      window.flotion.go(1);
                      if (window.flotion.state().kind !== 'rest') errors.push('state not rest after step change while kept');
                      window.heldClock.advance(2500);
                      document.getAnimations().forEach(a => a.finish());
                      stage.classList.remove('no-anim');
                      if (stage.outerHTML !== clean1) errors.push('step 1 markup mismatch after step change while kept');

                      // Step back while pointing on step 1.
                      const hit1 = [...document.querySelectorAll('.lens-hit')].find(h => !h.classList.contains('off'));
                      if (hit1) {
                        window.flotion.point(hit1.getAttribute('data-k'));
                        settle(0);
                        if (window.flotion.state().kind !== 'rest') errors.push('state not rest after stepping back');
                        if (stage.outerHTML !== clean0) errors.push('step 0 markup mismatch after stepping back');
                      }

                      // Autoplay: starting lets go, pointing is ignored while playing, clicking pauses and keeps.
                      window.flotion.pick(k0);
                      playBtn.click();
                      if (window.flotion.state().kind !== 'playing') errors.push('play did not enter playing state');
                      if (stage.hasAttribute('data-lens-on')) errors.push('starting play did not clear lighting');
                      if (window.flotion.point(k0) !== false) errors.push('pointing was not ignored while playing');
                      if (window.flotion.state().kind !== 'playing') errors.push('state left playing on ignored point');
                      hit0.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                      if (window.flotion.state().kind !== 'kept') errors.push('clicking a part during play did not keep it');
                      if (playBtn.getAttribute('aria-label') !== 'Play') errors.push('clicking a part during play did not pause play');
                      window.flotion.release();
                      return errors;
                    })()
                    """)
                if let err = c7Res.error {
                    record(false, "[\(name)] check 7 (step change & autoplay)", detail: err)
                } else {
                    let c7 = c7Res.value as? [String]
                    record(c7?.isEmpty == true, "[\(name)] check 7 (step change & autoplay)", detail: c7?.joined(separator: "; ") ?? "unexpected result")
                }
            }

            if lens.walk == nil {
                skipped += 1
            }
        }

        // Test-only tool contract verification (not shipped in any production document).
        let toolOK = await runTestToolContract(web: web, win: win)
        record(toolOK.ok, "[tool] full contract (show/release/probe/pick/grab/drag/drop/pointercancel/no-click-after-drop/key)", detail: toolOK.detail)

        // Walk the four Esc event orders on a stepped figure with held clock (orders a, b, c + activeElement=body).
        let escOrderOK = await runEscOrderWalk(web: web, win: win)
        record(escOrderOK.ok, "[esc-orders] tab/click/80ms-timer/esc orders", detail: escOrderOK.detail)

        // Verify leaving a centered stage into fig's margin clears lensDismissed and unpoints.
        let marginOK = await runStageMarginWalk(web: web, win: win)
        record(marginOK.ok, "[stage-margin] leave stage into fig margin clears dismissed & unpoints", detail: marginOK.detail)

        // Script + style/layout benchmark on 80 nodes and 200 arrows (batch of 200 point changes).
        let perfOK = await runPointPerfBudget(web: web, win: win)
        record(perfOK.ok, "[perf] 80 nodes / 200 arrows point <= 4 ms (script only)", detail: perfOK.detail)

        print("CHECKS: \(passed) passed, \(failed) failed, \(skipped) skipped")
        return failed == 0 ? 0 : 1
    }

    private static func runEscOrderWalk(web: WKWebView, win: NSWindow) async -> (ok: Bool, detail: String) {
        let src = """
            flow right
            idle: Idle
            run: Running
            done: Done
            idle -> run: start
            run -> done: finish
            step Start
              show idle
              show run
              show idle -> run
            step Run
              show done
              show run -> done
            """
        guard let scene = try? FlowScene(source: src) else {
            return (false, "could not build esc order scene")
        }
        let html = DiagramTemplate.flowDocument(scene)
        let doc = html.range(of: "<script>").map { html.replacingCharacters(in: $0, with: "<script>window.__flotionEscSeq = 1;\n\(heldClockScript)\n") } ?? html
        let w = max(708.0, scene.w)
        win.setContentSize(NSSize(width: w + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: w))))
        web.frame = NSRect(x: 0, y: 0, width: w + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: w)))
        web.loadHTMLString(doc, baseURL: nil)
        for _ in 0..<250 {
            if (try? await web.evaluateJavaScript("window.__flotionEscSeq === 1 && !!window.flotion") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard let out = try? await web.evaluateJavaScript("""
            (() => {
              const fig = document.getElementById('fig');
              const stage = document.getElementById('stage');
              const hit = document.querySelector('.lens-hit[data-k="n:run"]');
              if (!hit) return { ok: false, report: 'missing n:run hit' };
              const lines = [];
              const errors = [];
              const stateStr = () => {
                const s = window.flotion.state();
                return `${s.kind}(lensOn=${stage.hasAttribute('data-lens-on')},active=${document.activeElement?.getAttribute?.('data-k') || document.activeElement?.id || document.activeElement?.tagName || 'none'})`;
              };
              const reset = () => {
                window.flotion.release();
                stage.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
                window.heldClock.advance(200);
              };

              // (a) Tab to box -> click same box -> Esc -> pointermove -> pointerleave.
              reset();
              hit.focus();
              hit.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
              const a1 = stateStr();
              hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
              hit.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
              hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
              const a2 = stateStr();
              fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
              const a3 = stateStr();
              hit.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
              const a4 = stateStr();
              fig.dispatchEvent(new Event('pointerleave'));
              window.heldClock.advance(200);
              const a5 = stateStr();
              lines.push(`(a) tab->click->esc: tab=${a1} click=${a2} esc=${a3} move=${a4} leave=${a5}`);
              if (!a3.startsWith('rest(') || !a4.startsWith('rest(') || !a5.startsWith('rest(')) errors.push('(a) failed');

              // (b) Already kept -> Tab to same box -> click same box (toggles off) -> Esc -> pointermove.
              reset();
              window.flotion.pick('n:run');
              const b0 = stateStr();
              hit.focus();
              hit.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
              const b1 = stateStr();
              hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
              hit.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
              hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
              const b2 = stateStr();
              fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
              const b3 = stateStr();
              lines.push(`(b) kept->tab->click->esc: kept=${b0} tab=${b1} click=${b2} esc=${b3}`);
              if (!b2.startsWith('rest(') || !b3.startsWith('rest(')) errors.push('(b) failed');

              // (c) Tab -> click -> advance 80ms+ (so focusout leave timer fires) -> Esc.
              reset();
              hit.focus();
              hit.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
              hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
              hit.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
              hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
              window.heldClock.advance(120);
              const c1 = stateStr();
              fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
              const c2 = stateStr();
              lines.push(`(c) tab->click->120ms->esc: after120=${c1} esc=${c2}`);
              if (!c1.startsWith('kept(') || !c2.startsWith('rest(')) errors.push('(c) failed');

              // (c2) Tab -> mousedown -> hold >80ms (timer fires before click) -> click -> Esc.
              reset();
              hit.focus();
              hit.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
              hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
              hit.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
              window.heldClock.advance(120);
              const c2a = stateStr();
              hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
              const c2b = stateStr();
              fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
              const c2c = stateStr();
              lines.push(`(c2) tab->mousedown->120ms->click->esc: held=${c2a} click=${c2b} esc=${c2c}`);
              if (!c2b.startsWith('kept(') || !c2c.startsWith('rest(')) errors.push('(c2) failed');

              // (body) Kept while document.activeElement is document.body, Esc dispatched to body.
              reset();
              window.flotion.pick('n:run');
              document.activeElement?.blur?.();
              const d0 = stateStr();
              document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
              const d1 = stateStr();
              lines.push(`(body) kept->blur->esc-on-body: before=${d0} after=${d1}`);
              if (!d1.startsWith('rest(')) errors.push('(body) failed');

              return { ok: errors.length === 0, lines };
            })()
            """) as? [String: Any],
              let ok = out["ok"] as? Bool,
              let lines = out["lines"] as? [String] else {
            return (false, "js error in esc order walk")
        }
        for line in lines {
            print("ESC-ORDER \(line)")
        }
        return (ok, ok ? "" : lines.joined(separator: "; "))
    }

    private static func runStageMarginWalk(web: WKWebView, win: NSWindow) async -> (ok: Bool, detail: String) {
        let src = """
            flow right
            a: First
            b: Second
            a -> b
            """
        guard let scene = try? FlowScene(source: src) else {
            return (false, "could not build stage margin scene")
        }
        let html = DiagramTemplate.flowDocument(scene)
        let doc = html.range(of: "<script>").map { html.replacingCharacters(in: $0, with: "<script>window.__flotionMarginSeq = 1;\n\(heldClockScript)\n") } ?? html
        let w = max(708.0, scene.w)
        win.setContentSize(NSSize(width: w + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: w))))
        web.frame = NSRect(x: 0, y: 0, width: w + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: w)))
        web.loadHTMLString(doc, baseURL: nil)
        for _ in 0..<250 {
            if (try? await web.evaluateJavaScript("window.__flotionMarginSeq === 1 && !!window.flotion") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard let out = try? await web.evaluateJavaScript("""
            (() => {
              const fig = document.getElementById('fig');
              const stage = document.getElementById('stage');
              const hit = document.querySelector('.lens-hit[data-k="n:a"]');
              if (!hit) return { ok: false, lines: ['missing n:a hit'] };
              const fr = fig.getBoundingClientRect();
              const sr = stage.getBoundingClientRect();
              const errors = [];
              const lines = [`layout fig.w=${fr.width.toFixed(1)} stage.w=${sr.width.toFixed(1)}`];
              if (!(sr.width < fr.width - 20)) errors.push(`stage not narrower than fig (${sr.width} vs ${fr.width})`);
              const marginX = fr.left + 4, marginY = sr.top + sr.height / 2;
              const leaveStageIntoMargin = () => {
                // Browser order when crossing from a box straight into fig's margin:
                // pointerleave on stage (non-bubbling), then pointermove on fig (no stage pointermove, no fig pointerleave).
                hit.dispatchEvent(new PointerEvent('pointerout', { relatedTarget: fig, pointerType: 'mouse', bubbles: true }));
                stage.dispatchEvent(new PointerEvent('pointerleave', { relatedTarget: fig, pointerType: 'mouse', bubbles: false }));
                fig.dispatchEvent(new PointerEvent('pointermove', { clientX: marginX, clientY: marginY, pointerType: 'mouse', bubbles: true }));
              };

              // (a) keep -> Esc -> leave stage into fig margin -> return to same box -> expect pointing.
              hit.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
              hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
              fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
              const aEsc = window.flotion.state().kind;
              leaveStageIntoMargin();
              hit.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
              const aBack = window.flotion.state().kind;
              lines.push(`(a) keep->esc->margin->return: esc=${aEsc} back=${aBack}`);
              if (aEsc !== 'rest') errors.push(`(a) Esc left state=${aEsc}`);
              if (aBack !== 'pointing') errors.push(`(a) returning after margin leave stayed ${aBack}`);

              // (b) point -> leave stage into fig margin -> wait past letGo (80 ms) -> expect rest.
              window.flotion.release();
              hit.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'mouse', bubbles: true }));
              const bPoint = window.flotion.state().kind;
              leaveStageIntoMargin();
              window.heldClock.advance(120);
              const bAfter = window.flotion.state().kind;
              lines.push(`(b) point->margin->120ms: point=${bPoint} after=${bAfter}`);
              if (bPoint !== 'pointing') errors.push(`(b) initial point gave ${bPoint}`);
              if (bAfter !== 'rest') errors.push(`(b) leaving stage into margin left state=${bAfter}`);

              return { ok: errors.length === 0, lines: lines.concat(errors) };
            })()
            """) as? [String: Any],
              let ok = out["ok"] as? Bool,
              let lines = out["lines"] as? [String] else {
            return (false, "js error in stage margin walk")
        }
        for line in lines {
            print("STAGE-MARGIN \(line)")
        }
        return (ok, ok ? "" : lines.joined(separator: "; "))
    }

    private static func runTestToolContract(web: WKWebView, win: NSWindow) async -> (ok: Bool, detail: String) {
        guard let scene = try? FlowScene(source: "flow right\na: Alpha\nb: Beta\na -> b") else {
            return (false, "could not build tool test scene")
        }
        let html = DiagramTemplate.flowDocument(scene)
        let testTool = """
            window.__toolLog = [];
            const flowTool = {
              show(ctx) { window.__toolLog.push('show:' + ctx.shown); return false; },
              release() { window.__toolLog.push('release'); },
              probe(pt, key) { window.__toolLog.push('probe:' + key); return key; },
              pick(idx) { window.__toolLog.push('pick:' + idx); return false; },
              grab(pt) { window.__toolLog.push('grab'); return pt[0] < 80; },
              drag(pt) { window.__toolLog.push('drag'); return true; },
              drop() { window.__toolLog.push('drop'); return true; },
              key(e) { if (e.key === 'x') { window.__toolLog.push('key:x'); return true; } return false; },
            };
            window.__flotionToolTest = 1;
            """
        let doc = html.range(of: "<script>").map { html.replacingCharacters(in: $0, with: "<script>\(testTool)\n") } ?? html
        win.setContentSize(NSSize(width: 708 + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: 708))))
        web.frame = NSRect(x: 0, y: 0, width: 708 + 2 * DiagramTemplate.flowBleed, height: max(40, scene.displayHeight(forWidth: 708)))
        web.loadHTMLString(doc, baseURL: nil)
        for _ in 0..<250 {
            if (try? await web.evaluateJavaScript("window.__flotionToolTest === 1 && !!window.flotion") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let res = (try? await web.evaluateJavaScript("""
            (() => {
              const stage = document.getElementById('stage');
              const fig = document.getElementById('fig');
              const hit = document.querySelector('.lens-hit[data-k="n:a"]');
              const r = stage.getBoundingClientRect();
              const errors = [];
              // grab -> drag -> pointerleave on stage stays dragging -> drop suppresses immediate click
              stage.dispatchEvent(new PointerEvent('pointerdown', { clientX: r.left + 10, clientY: r.top + 10, pointerId: 1, bubbles: true, cancelable: true }));
              if (window.flotion.state().kind !== 'dragging') errors.push('grab did not enter dragging');
              stage.dispatchEvent(new PointerEvent('pointerleave', { pointerType: 'mouse', bubbles: false }));
              if (window.flotion.state().kind !== 'dragging') errors.push('stage pointerleave ended dragging');
              stage.dispatchEvent(new PointerEvent('pointermove', { clientX: r.left + 30, clientY: r.top + 10, pointerId: 1, bubbles: true }));
              stage.dispatchEvent(new PointerEvent('pointerup', { clientX: r.left + 30, clientY: r.top + 10, pointerId: 1, bubbles: true }));
              if (window.flotion.state().kind !== 'rest') errors.push('drop did not return to rest');
              hit.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
              if (window.flotion.state().kind !== 'rest') errors.push('click after drop was not suppressed');
              // pointercancel releases drag too
              stage.dispatchEvent(new PointerEvent('pointerdown', { clientX: r.left + 10, clientY: r.top + 10, pointerId: 2, bubbles: true, cancelable: true }));
              stage.dispatchEvent(new PointerEvent('pointercancel', { pointerId: 2, bubbles: true }));
              if (window.flotion.state().kind !== 'rest') errors.push('pointercancel did not return to rest');
              // probe, show, release, pick, key
              hit.dispatchEvent(new PointerEvent('pointermove', { clientX: r.left + 20, clientY: r.top + 20, pointerType: 'mouse', bubbles: true }));
              window.flotion.pick('n:a');
              fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'x', bubbles: true, cancelable: true }));
              window.flotion.release();
              // Esc dismisses probed part too until moving off or elsewhere.
              window.flotion.pick('n:a');
              fig.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
              hit.dispatchEvent(new PointerEvent('pointermove', { clientX: r.left + 20, clientY: r.top + 20, pointerType: 'mouse', bubbles: true }));
              if (window.flotion.state().kind !== 'rest') errors.push('probed pointermove right after Esc re-lit part');
              stage.dispatchEvent(new PointerEvent('pointermove', { clientX: r.left + 2, clientY: r.top + 2, pointerType: 'mouse', bubbles: true }));
              hit.dispatchEvent(new PointerEvent('pointermove', { clientX: r.left + 20, clientY: r.top + 20, pointerType: 'mouse', bubbles: true }));
              if (window.flotion.state().kind !== 'pointing') errors.push('probed move off and back on after Esc did not re-light');
              window.flotion.release();
              for (const need of ['grab', 'drag', 'drop', 'probe:n:a', 'show:0', 'pick:0', 'release', 'key:x']) {
                if (!window.__toolLog.includes(need)) errors.push('missing hook call: ' + need);
              }
              return errors;
            })()
            """) as? [String]) ?? ["js error"]
        return (res.isEmpty, res.joined(separator: "; "))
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
        let doc = html.range(of: "<script>").map { html.replacingCharacters(in: $0, with: "<script>window.__flotionLoadSeq = 80200;\n") } ?? html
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
              const keys = [...document.querySelectorAll('.lens-hit')].filter(h => h.getAttribute('data-k').startsWith('n:')).map(h => h.getAttribute('data-k'));
              const node = document.querySelector('.node');
              const stage = document.getElementById('stage');
              const N = 200;
              let scriptTotal = 0;
              for (let i = 0; i < N; i++) {
                const k = keys[i % keys.length];
                const t0 = performance.now();
                window.flotion.point(k);
                scriptTotal += performance.now() - t0;
                window.flotion.release();
              }
              let layoutTotal = 0;
              for (let i = 0; i < N; i++) {
                const k = keys[i % keys.length];
                const t0 = performance.now();
                window.flotion.point(k);
                stage.getBoundingClientRect();
                getComputedStyle(node).opacity;
                layoutTotal += performance.now() - t0;
                window.flotion.release();
              }
              return { scriptAvg: scriptTotal / N, layoutAvg: layoutTotal / N, count: N };
            })()
            """) as? [String: Double] else {
            return (false, "js timing failed")
        }
        let scriptAvg = stats["scriptAvg"] ?? 999
        let layoutAvg = stats["layoutAvg"] ?? 999
        let msg = String(format: "script=%.2f ms/change (budget <= 4.00 ms), with style+layout=%.2f ms/change (no budget)", scriptAvg, layoutAvg)
        print("PERF figure-point-80x200 (200 changes): \(msg)")
        return (scriptAvg <= 4.0, msg)
    }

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
