import Foundation

/// Turns a stored diagram into the HTML document the app's sandboxed web view loads.
/// Every document gets a strict Content-Security-Policy and the Flotion theme variables.
/// A Flow diagram is drawn by Flotion's own player from a resolved scene, so none of its
/// content runs as code; the older steps and html formats carry author-written markup.
public enum DiagramTemplate {
    /// No network of any kind: only inline styles and scripts, and data: images and fonts.
    public static let contentSecurityPolicy =
        "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:"

    static let head = """
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <style>
        :root {
          color-scheme: light dark;
          --fl-bg: #FCFBF8; --fl-text: #1C1B18; --fl-muted: #69655C; --fl-quiet: #8C877B; --fl-accent: #2F45C5;
          --fl-border: #E3DFD6; --fl-rule: #E3DFD6; --fl-soft: rgba(28,27,24,0.05); --fl-wash: rgba(28,27,24,0.05);
          --fl-line: #8C877B; --fl-node-border: #8C877B; --fl-node: #FCFBF8; --fl-group: #F7F5F0; --fl-raised: #FFFFFF;
          --fl-accent-wash: rgba(47,69,197,0.09); --fl-on-accent: #FFFFFF;
          --fl-good: #2C6A48; --fl-warn: #8F5B00; --fl-bad: #A8322D;
          --fl-n1: rgba(28,27,24,0.22); --fl-n2: rgba(28,27,24,0.12); --fl-n3: rgba(28,27,24,0.05);
          --fl-area-accent: rgba(47,69,197,0.18); --fl-area-good: rgba(44,106,72,0.18);
          --fl-area-warn: rgba(143,91,0,0.18); --fl-area-bad: rgba(168,50,45,0.18); --fl-area-muted: rgba(28,27,24,0.07);
          --fl-font: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
          --fl-serif: ui-serif, "New York", Georgia, serif;
        }
        @media (prefers-color-scheme: dark) {
          :root { --fl-bg: #181715; --fl-text: #E9E6DF; --fl-muted: #A09B90; --fl-quiet: #777268; --fl-accent: #9DAAFF;
                  --fl-border: #312F2A; --fl-rule: #312F2A; --fl-soft: rgba(233,230,223,0.07); --fl-wash: rgba(233,230,223,0.07);
                  --fl-line: #777268; --fl-node-border: #777268; --fl-node: #181715; --fl-group: #1D1C19; --fl-raised: #23211E;
                  --fl-accent-wash: rgba(157,170,255,0.13); --fl-on-accent: #15141F;
                  --fl-good: #82C29D; --fl-warn: #DDAA4C; --fl-bad: #E88F86;
                  --fl-n1: rgba(233,230,223,0.28); --fl-n2: rgba(233,230,223,0.16); --fl-n3: rgba(233,230,223,0.07);
                  --fl-area-accent: rgba(157,170,255,0.25); --fl-area-good: rgba(130,194,157,0.24);
                  --fl-area-warn: rgba(221,170,76,0.24); --fl-area-bad: rgba(232,143,134,0.24); --fl-area-muted: rgba(233,230,223,0.08); }
        }
        html, body { margin: 0; height: 100%; background: transparent; color: var(--fl-text);
                     font-family: var(--fl-font); font-size: 14px; -webkit-font-smoothing: antialiased; text-rendering: geometricPrecision; }
        </style>
        """

    public static func document(for diagram: Diagram) -> String {
        switch diagram.format {
        case .html: htmlDocument(diagram.source)
        case .steps: stepsDocument((try? decodeJSON([DiagramStep].self, diagram.source)) ?? [])
        case .flow: (try? FlowScene(source: diagram.source)).map(flowDocument) ?? htmlDocument("<p style=\"color:var(--fl-muted)\">Flotion could not read this figure. Ask the assistant to redraw it, or delete it.</p>")
        }
    }

    /// A free-form document keeps its own structure; the policy and theme go first in its head.
    static func htmlDocument(_ source: String) -> String {
        if let range = source.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            return source.replacingCharacters(in: range, with: source[range] + head)
        }
        if let range = source.range(of: "<html[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            return source.replacingCharacters(in: range, with: source[range] + "<head>\(head)</head>")
        }
        return "<!doctype html><html><head>\(head)</head><body>\(source)</body></html>"
    }

    static func stepsDocument(_ steps: [DiagramStep]) -> String {
        let sections = steps.enumerated().map { index, step in
            """
            <section class="step\(index == 0 ? " on" : "")">
              <div class="stage">\(step.svg ?? step.html ?? "")</div>
              <div class="words">
                \(step.title.map { "<h2>\(escape($0))</h2>" } ?? "")
                \(step.caption.map { "<p>\(escape($0))</p>" } ?? "")
              </div>
            </section>
            """
        }.joined(separator: "\n")
        let dots = steps.indices.map { "<button class=\"dot\" data-i=\"\($0)\" aria-label=\"Step \($0 + 1)\"></button>" }.joined()

        return """
            <!doctype html><html><head>\(head)
            <style>
            body { display: flex; flex-direction: column; }
            .deck { position: relative; flex: 1; min-height: 0; }
            .step { position: absolute; inset: 0; display: flex; flex-direction: column; opacity: 0;
                    transition: opacity .32s ease; pointer-events: none; }
            .step.on { opacity: 1; pointer-events: auto; }
            .stage { flex: 1; min-height: 0; display: flex; align-items: center; justify-content: center; padding: 8px 0 0; }
            .stage > svg { width: 100%; height: 100%; }
            .words { padding: 10px 0 2px; min-height: 44px; font-size: 14px; line-height: 21px; }
            .words h2 { display: inline; margin: 0 .5em 0 0; font-size: 14px; font-weight: 600; }
            .words p { display: inline; margin: 0; }
            .bar { display: flex; align-items: center; gap: 4px; padding: 6px 0 8px; }
            .bar button { all: unset; box-sizing: border-box; cursor: pointer; }
            .bar .nav { width: 24px; height: 24px; border-radius: 5px; display: grid; place-items: center; color: var(--fl-muted);
                        transition: background .12s ease, color .12s ease; }
            .bar .nav svg { width: 12px; height: 12px; fill: none; stroke: currentColor; stroke-width: 1.4; stroke-linecap: round; stroke-linejoin: round; }
            .bar .nav.play svg { fill: currentColor; stroke: none; }
            .bar .nav:hover { background: var(--fl-soft); color: var(--fl-text); }
            .bar button:focus-visible { outline: 2px solid var(--fl-accent); outline-offset: -2px; }
            .bar .nav[disabled] { opacity: .35; cursor: default; background: none; color: var(--fl-muted); }
            .dots { display: flex; gap: 2px; margin-right: 8px; }
            .bar .dot { width: 16px; height: 24px; border-radius: 5px; position: relative; }
            .bar .dot::before { content: ""; position: absolute; left: 4.5px; top: 8.5px; width: 7px; height: 7px; border-radius: 50%;
                                background: var(--fl-bg); box-shadow: inset 0 0 0 1.25px var(--fl-quiet); }
            .bar .dot.on::before { background: var(--fl-accent); box-shadow: none; }
            .bar .dot:hover::before { box-shadow: inset 0 0 0 1.25px var(--fl-muted); }
            .count { color: var(--fl-muted); font-size: 12px; font-variant-numeric: tabular-nums; min-width: 38px; margin-right: auto; }
            @media (prefers-reduced-motion: reduce) { .step, .bar .nav { transition: none; } }
            </style></head>
            <body>
            <div class="deck">\(sections)</div>
            <div class="bar">
              <div class="dots">\(dots)</div>
              <span class="count" id="count"></span>
              <button class="nav" id="prev" aria-label="Previous step"><svg viewBox="0 0 12 12"><path d="M7.5 2.5 4 6l3.5 3.5"/></svg></button>
              <button class="nav" id="next" aria-label="Next step"><svg viewBox="0 0 12 12"><path d="M4.5 2.5 8 6 4.5 9.5"/></svg></button>
              <button class="nav play" id="play" aria-label="Play"><svg viewBox="0 0 12 12"><path id="play-icon" d="M3.5 2.2v7.6L9.8 6z"/></svg></button>
            </div>
            <script>
            (function () {
              var steps = document.querySelectorAll('.step'), dots = document.querySelectorAll('.dot');
              var prev = document.getElementById('prev'), next = document.getElementById('next');
              var play = document.getElementById('play'), count = document.getElementById('count');
              var playIcon = document.getElementById('play-icon');
              var index = 0, timer = null;
              function go(i) {
                index = Math.max(0, Math.min(steps.length - 1, i));
                steps.forEach(function (s, k) { s.classList.toggle('on', k === index); });
                dots.forEach(function (d, k) {
                  d.classList.toggle('on', k === index);
                  if (k === index) d.setAttribute('aria-current', 'step'); else d.removeAttribute('aria-current');
                });
                prev.disabled = index === 0; next.disabled = index === steps.length - 1;
                count.textContent = (index + 1) + ' / ' + steps.length;
              }
              function icon(playing) {
                playIcon.setAttribute('d', playing ? 'M3.3 2.5h2v7h-2zM6.7 2.5h2v7h-2z' : 'M3.5 2.2v7.6L9.8 6z');
                play.setAttribute('aria-label', playing ? 'Pause' : 'Play');
              }
              function stop() { clearInterval(timer); timer = null; icon(false); }
              function start() {
                if (index === steps.length - 1) go(0);
                icon(true);
                timer = setInterval(function () { if (index >= steps.length - 1) stop(); else go(index + 1); }, 2200);
              }
              prev.onclick = function () { stop(); go(index - 1); };
              next.onclick = function () { stop(); go(index + 1); };
              play.onclick = function () { timer ? stop() : start(); };
              dots.forEach(function (d) { d.onclick = function () { stop(); go(+d.dataset.i); }; });
              document.addEventListener('keydown', function (e) {
                if (e.key === 'ArrowRight') { stop(); go(index + 1); }
                if (e.key === 'ArrowLeft') { stop(); go(index - 1); }
              });
              window.flotion = { count: steps.length, go: go, index: function () { return index; } };
              go(0);
            })();
            </script>
            </body></html>
            """
    }

    // MARK: Flow

    /// The scene travels as JSON in a data block. Text from it only ever reaches the page through
    /// `textContent`, and `<` is escaped so no label can close the block early.
    public static func flowDocument(_ scene: FlowScene) -> String {
        let json = ((try? encodeJSON(scene)) ?? "{}").replacingOccurrences(of: "<", with: "\\u003c")
        return """
            <!doctype html><html><head>\(head)<style>\(flowStyle)</style></head>
            <body>
            <div class="fig" id="fig" tabindex="0">
              <svg class="stage" id="stage" role="group"></svg>
              <div class="strip">
                <div class="stations" id="dots" role="group" aria-label="Steps"><i class="fill" id="fill"></i></div>
                <div class="cap">
                  <div class="cap-box" aria-live="polite">
                    <div class="cap-copy" id="caption"><span class="cap-title" id="cap-title"></span><span class="cap-text" id="cap-text"></span></div>
                    <div class="ans-copy" id="step-ans" hidden><span class="ans-lead" id="step-ans-lead"></span><span class="ans-body" id="step-ans-body"></span></div>
                  </div>
                  <div class="controls">
                    <button class="nav" id="prev" aria-label="Previous step"><svg viewBox="0 0 12 12"><path d="M7.5 2.5 4 6l3.5 3.5"/></svg></button>
                    <button class="nav" id="next" aria-label="Next step"><svg viewBox="0 0 12 12"><path d="M4.5 2.5 8 6 4.5 9.5"/></svg></button>
                    <button class="nav play" id="play" aria-label="Play"><svg viewBox="0 0 12 12"><path id="play-icon" d=""/></svg></button>
                  </div>
                </div>
              </div>
              <div class="foot" id="foot" hidden>
                <p class="ans" id="ans" aria-live="polite"><span class="ans-lead" id="ans-lead"></span><span class="ans-body" id="ans-body"></span></p>
              </div>
            </div>
            <script type="application/json" id="scene">\(json)</script>
            <script>\(flowPlayer(for: scene))</script>
            </body></html>
            """
    }

    /// How far a Flow figure's web view reaches past the text column on each side. The figure itself keeps
    /// to the column; the margin is room for what draws just outside it, such as a focus ring.
    public static let flowBleed = 4.0

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
