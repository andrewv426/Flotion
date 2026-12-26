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
              <svg class="stage" id="stage" role="img"></svg>
              <div class="strip">
                <div class="stations" id="dots" role="group" aria-label="Steps"><i class="fill" id="fill"></i></div>
                <div class="cap">
                  <div class="cap-box" aria-live="polite"><div class="cap-copy" id="caption"><span class="cap-title" id="cap-title"></span><span class="cap-text" id="cap-text"></span></div></div>
                  <div class="controls">
                    <button class="nav" id="prev" aria-label="Previous step"><svg viewBox="0 0 12 12"><path d="M7.5 2.5 4 6l3.5 3.5"/></svg></button>
                    <button class="nav" id="next" aria-label="Next step"><svg viewBox="0 0 12 12"><path d="M4.5 2.5 8 6 4.5 9.5"/></svg></button>
                    <button class="nav play" id="play" aria-label="Play"><svg viewBox="0 0 12 12"><path id="play-icon" d=""/></svg></button>
                  </div>
                </div>
              </div>
            </div>
            <script type="application/json" id="scene">\(json)</script>
            <script>\(flowPlayer)</script>
            </body></html>
            """
    }

    /// How far a Flow figure's web view reaches past the text column on each side. The figure itself keeps
    /// to the column; the margin is room for what draws just outside it, such as a focus ring.
    public static let flowBleed = 4.0

    static let flowStyle = #"""
        body { overflow: hidden; padding: 0 \#(Int(flowBleed))px; }
        .fig { outline: none; height: 100%; display: flex; flex-direction: column; --motion-ease: cubic-bezier(.2,.7,.2,1); }
        .stage { flex: none; display: block; margin: 0 auto; width: 100%; height: auto; overflow: visible; }
        .stage.no-anim, .stage.no-anim * { transition: none !important; }

        .group rect { fill: none; stroke: var(--fl-rule); stroke-width: 1; }
        .group text { fill: var(--fl-muted); font-size: 12px; }
        .group, .node, .edge, .elabel { transition: opacity .26s var(--motion-ease); }
        .dim { opacity: .28; }
        .off { opacity: 0; }

        .node .inner { transform-box: fill-box; transform-origin: center; transition: transform .32s var(--motion-ease); }
        .node.off .inner { transform: translateY(5px) scale(.96); }
        .shape { fill: var(--fl-node); stroke: var(--fl-line); stroke-width: 1.25; transition: stroke .26s ease; }
        .ring { fill: none; stroke: var(--tone, var(--fl-accent)); stroke-width: 1.5; opacity: 0; pointer-events: none;
                transform-box: fill-box; transform-origin: center; }
        .label { fill: var(--fl-muted); font-size: 14px; font-weight: 500; transition: transform .26s var(--motion-ease), fill .26s ease; }
        .tag { fill: var(--fl-muted); font-size: 12px; transition: fill .26s ease; }
        .node.active .shape { stroke: var(--fl-text); }
        .node.active .label { fill: var(--fl-text); }
        .node[data-tone="accent"] { --tone: var(--fl-accent); }
        .node[data-tone="good"] { --tone: var(--fl-good); }
        .node[data-tone="warn"] { --tone: var(--fl-warn); }
        .node[data-tone="bad"] { --tone: var(--fl-bad); }
        .node[data-tone]:not([data-tone="muted"]) .shape { stroke: var(--tone); }
        .node[data-tone]:not([data-tone="muted"]) .tag { fill: var(--tone); }
        .node[data-tone="muted"] .shape { stroke: var(--fl-line); stroke-dasharray: 3 3; }
        .node[data-tone="muted"] .label { fill: var(--fl-muted); }

        .node.shape-start .shape { fill: var(--fl-muted); stroke: var(--fl-muted); }
        .node.shape-start.active .shape { fill: var(--fl-text); stroke: var(--fl-text); }
        .node.shape-start[data-tone]:not([data-tone="muted"]) .shape { fill: var(--tone); stroke: var(--tone); }
        .node.shape-start[data-tone="muted"] .shape { fill: var(--fl-line); stroke: var(--fl-line); stroke-dasharray: none; }
        .end-core { fill: var(--fl-muted); transition: fill .26s ease; }
        .node.shape-end.active .end-core { fill: var(--fl-text); }
        .node.shape-end[data-tone]:not([data-tone="muted"]) .end-core { fill: var(--tone); }
        .node.shape-end[data-tone="muted"] .end-core { fill: var(--fl-line); }

        .tsep { stroke: var(--fl-rule); stroke-width: 1; }
        .trow-bg { fill: transparent; transition: fill .24s ease; }
        .trow[data-tone="accent"] { --tone: var(--fl-accent); --area: var(--fl-area-accent); }
        .trow[data-tone="good"] { --tone: var(--fl-good); --area: var(--fl-area-good); }
        .trow[data-tone="warn"] { --tone: var(--fl-warn); --area: var(--fl-area-warn); }
        .trow[data-tone="bad"] { --tone: var(--fl-bad); --area: var(--fl-area-bad); }
        .trow[data-tone="muted"] { --tone: var(--fl-muted); --area: var(--fl-area-muted); }
        .trow[data-tone] .trow-bg { fill: var(--area); }
        .trow[data-tone]:not([data-tone="muted"]) .tname { fill: var(--tone); font-weight: 500; }
        .trow[data-tone]:not([data-tone="muted"]) .ttype { fill: var(--tone); opacity: .82; }
        .tname { fill: var(--fl-text); font-size: 12px; font-variant-numeric: tabular-nums; }
        .ttype { fill: var(--fl-muted); font-size: 12px; font-variant-numeric: tabular-nums; }
        .eend { fill: var(--fl-muted); font-size: 11px; font-variant-numeric: tabular-nums; paint-order: stroke; stroke: var(--fl-bg);
                stroke-width: 4px; stroke-linejoin: round; transition: opacity .26s var(--motion-ease); }

        .line { fill: none; stroke: var(--fl-line); stroke-width: 1.25; stroke-linecap: round; stroke-linejoin: round;
                transition: stroke .18s ease, stroke-width .18s ease, stroke-dashoffset .32s ease; }
        .edge.solid .line { stroke-dasharray: 1; stroke-dashoffset: 0; }
        .edge.solid.off .line { stroke-dashoffset: 1; }
        .edge.dashed .line { stroke-dasharray: 4 4; }
        .edge.solid.off .head { opacity: 0; transition: opacity .1s ease; }
        .head { fill: var(--fl-line); stroke: var(--fl-line); stroke-width: 1; stroke-linejoin: round;
                transition: fill .25s ease, stroke .25s ease, opacity .14s ease .2s; } /* A new line reaches its head first. */
        .direction { opacity: 0; transition: opacity .26s var(--motion-ease); }
        .edge.at-hi .direction.hi, .edge.at-lo .direction.lo, .edge.at-both .direction.both, .edge.at-none .direction.none { opacity: 1; }
        .edge.live .line { stroke: var(--fl-accent); stroke-width: 1.75; }
        .edge.live .head { fill: var(--fl-accent); stroke: var(--fl-accent); }
        .elabel { fill: var(--fl-muted); font-size: 12px; font-weight: 500; paint-order: stroke; stroke: var(--fl-bg);
                  stroke-width: 5px; stroke-linejoin: round; transition: opacity .26s var(--motion-ease), fill .18s ease; }
        .elabel.live { fill: var(--fl-accent); }
        .token { fill: var(--fl-accent); stroke: var(--fl-bg); stroke-width: 1.5; }
        .message-trail { fill: none; stroke: var(--fl-accent); stroke-linecap: round; pointer-events: none; }

        .mark { transition: opacity .26s var(--motion-ease); }
        .mark.dim { opacity: .28; }
        /* A dimmed dot stays opaque, tinted toward the page, so a line behind it does not show through. */
        .mark.dim.m-dot { opacity: 1; }
        .mark.dim.m-dot path { fill: color-mix(in srgb, var(--fl-bg) 72%, var(--tone, var(--fl-text))); }
        .mark.off { opacity: 0; }
        .mark path, .mark text { transition: fill .24s ease, stroke .24s ease; }
        .mark.enter path, .mark.enter text { transition: none; }
        .mark[data-tone="accent"] { --tone: var(--fl-accent); --area: var(--fl-area-accent); }
        .mark[data-tone="good"] { --tone: var(--fl-good); --area: var(--fl-area-good); }
        .mark[data-tone="warn"] { --tone: var(--fl-warn); --area: var(--fl-area-warn); }
        .mark[data-tone="bad"] { --tone: var(--fl-bad); --area: var(--fl-area-bad); }
        .mark[data-tone="muted"] { --tone: var(--fl-muted); --area: var(--fl-area-muted); }
        .mark[data-tone="n1"] { --area: var(--fl-n1); }
        .mark[data-tone="n2"] { --area: var(--fl-n2); }
        .mark[data-tone="n3"] { --area: var(--fl-n3); }
        .m-axis path { fill: none; stroke: var(--fl-line); stroke-width: 1.25; stroke-linecap: round; }
        .m-grid path { fill: none; stroke: var(--fl-rule); stroke-width: 1; }
        .m-tick path { fill: none; stroke: var(--fl-line); stroke-width: 1; }
        .m-tick text { fill: var(--fl-muted); font-size: 12px; font-variant-numeric: tabular-nums; }
        .m-area path { fill: var(--area, var(--fl-n2)); stroke: var(--fl-bg); stroke-width: 1.1; stroke-linejoin: round; }
        .m-area.active[data-tone]:not([data-tone="n1"]):not([data-tone="n2"]):not([data-tone="n3"]):not([data-tone="muted"]) path {
          stroke: var(--fl-bg);
        }
        .m-band path { fill: var(--area, var(--fl-n2)); stroke: none; }
        /* Lanes bars are opaque tints of the band tones, so grid and `at` lines behind a bar do not show through it. */
        .m-bar[data-tone="accent"] { --bar-ink: var(--fl-accent); --bar-pct: 18%; }
        .m-bar[data-tone="good"] { --bar-ink: var(--fl-good); --bar-pct: 18%; }
        .m-bar[data-tone="warn"] { --bar-ink: var(--fl-warn); --bar-pct: 18%; }
        .m-bar[data-tone="bad"] { --bar-ink: var(--fl-bad); --bar-pct: 18%; }
        .m-bar[data-tone="muted"] { --bar-ink: var(--fl-muted); --bar-pct: 7%; }
        .m-bar[data-tone="n1"] { --bar-ink: var(--fl-text); --bar-pct: 22%; }
        .m-bar[data-tone="n2"] { --bar-ink: var(--fl-text); --bar-pct: 12%; }
        .m-bar[data-tone="n3"] { --bar-ink: var(--fl-text); --bar-pct: 5%; }
        .m-bar path { fill: color-mix(in srgb, var(--fl-bg) calc(100% - var(--bar-pct, 12%)), var(--bar-ink, var(--fl-text))); stroke: none; }
        /* A dimmed bar stays opaque: .28 of its tint over the page, so lines behind it stay hidden. */
        .mark.dim.m-bar { opacity: 1; }
        .mark.dim.m-bar path { fill: color-mix(in srgb, var(--fl-bg) calc(100% - .28 * var(--bar-pct, 12%)), var(--bar-ink, var(--fl-text))); }
        .m-line path { fill: none; stroke: var(--tone, var(--fl-line)); stroke-width: 1.5; stroke-linecap: round; stroke-linejoin: round; }
        .m-line.active:not([data-tone]) path { stroke: var(--fl-text); }
        .m-dot path { fill: var(--tone, var(--fl-text)); stroke: var(--fl-bg); stroke-width: 1.25; }
        .m-frame path { fill: none; stroke: var(--tone, var(--fl-line)); stroke-width: 1.25; stroke-linejoin: round; }
        .m-leader path { fill: none; stroke: var(--tone, var(--fl-line)); stroke-width: 1; stroke-linecap: round; stroke-linejoin: round; }
        .m-title text { fill: var(--tone, var(--fl-muted)); font-size: 14px; font-weight: 500; font-variant-numeric: tabular-nums; }
        .m-title.active:not([data-tone]) text { fill: var(--fl-text); }
        .m-value text { fill: var(--tone, var(--fl-muted)); font-size: 12px; font-variant-numeric: tabular-nums; }
        .m-note text { fill: var(--tone, var(--fl-muted)); font-size: 12px; font-variant-numeric: tabular-nums; }
        .mark.halo text { paint-order: stroke; stroke: var(--fl-bg); stroke-width: 5px; stroke-linejoin: round; }
        .ghost { pointer-events: none; }

        .strip { flex: 1; min-height: 0; display: flex; flex-direction: column; }
        .static .strip { display: none; }
        .stations { flex: none; position: relative; display: grid; grid-auto-flow: column; grid-auto-columns: minmax(0, 1fr);
                    margin-top: 16px; height: 32px; }
        .stations::before { content: ""; position: absolute; left: 4px; right: 0; top: 4.5px; height: 1px; background: var(--fl-rule); }
        .fill { position: absolute; left: 4px; top: 4px; height: 1.5px; width: 0; background: var(--fl-accent);
                transition: width .42s cubic-bezier(.3,.7,.2,1); }
        .dot { all: unset; position: relative; box-sizing: border-box; height: 32px; padding: 16px 8px 0 0; cursor: pointer;
               font-size: 12px; line-height: 16px; color: var(--fl-muted); white-space: nowrap; }
        .dot::before { content: ""; position: absolute; left: 1px; top: 1.5px; width: 7px; height: 7px; border-radius: 50%;
                       background: var(--fl-bg); box-shadow: inset 0 0 0 1.25px var(--fl-quiet); }
        .dot.past::before { background: var(--fl-accent); box-shadow: none; }
        .dot.now { color: var(--fl-text); font-weight: 500; }
        .dot.now::before { left: 0; top: 0; width: 10px; height: 10px; background: var(--fl-accent); box-shadow: 0 0 0 3px var(--fl-bg); }
        .dot:hover { color: var(--fl-text); }
        .dot:hover:not(.now):not(.past)::before { box-shadow: inset 0 0 0 1.25px var(--fl-muted); }
        .dot span { border-radius: 3px; }
        .dot:focus-visible span { outline: 2px solid var(--fl-accent); outline-offset: 1px; }
        .dot .num { display: none; font-variant-numeric: tabular-nums; }
        .numbered .dot .title { display: none; }
        .numbered .dot .num { display: inline; }

        .cap { flex: 1; min-height: 21px; display: flex; gap: 16px; align-items: flex-start; margin-top: 10px; }
        .cap-box { position: relative; flex: 1; align-self: stretch; }
        .cap-copy { position: absolute; top: 0; left: 0; right: 0; font-size: 14px; line-height: 21px; color: var(--fl-text); }
        .cap-copy[aria-hidden] { pointer-events: none; user-select: none; }
        .cap-title { font-weight: 600; margin-right: .5em; }
        .cap-title:empty { margin: 0; }
        .fig:not(.numbered) .cap-title { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
        .controls { flex: none; display: flex; gap: 4px; margin-top: -1.5px; }
        .controls button { all: unset; box-sizing: border-box; width: 24px; height: 24px; border-radius: 5px; display: grid; place-items: center;
                           color: var(--fl-muted); cursor: pointer; transition: background .12s ease, color .12s ease; }
        .controls button:hover { background: var(--fl-soft); color: var(--fl-text); }
        .controls button:focus-visible { outline: 2px solid var(--fl-accent); outline-offset: -2px; }
        .controls button[disabled] { opacity: .35; cursor: default; background: none; color: var(--fl-muted); }
        .controls svg { width: 12px; height: 12px; fill: none; stroke: currentColor; stroke-width: 1.4; stroke-linecap: round; stroke-linejoin: round; }
        .controls .play svg { fill: currentColor; stroke: none; }
        @media (prefers-reduced-motion: reduce) { .fill, .controls button { transition: none; } }
        """#

    /// Draws a persistent scene and animates its changes as the player moves between steps.
    static let flowPlayer = #"""
        (function () {
          const S = JSON.parse(document.getElementById('scene').textContent);
          const NS = 'http://www.w3.org/2000/svg';
          const el = (name, attrs, text) => {
            const e = document.createElementNS(NS, name);
            for (const k in attrs) e.setAttribute(k, attrs[k]);
            if (text != null) e.textContent = text;
            return e;
          };
          const $ = id => document.getElementById(id);
          const fig = $('fig'), stage = $('stage');
          const caption = $('caption'), captionTitle = $('cap-title'), captionText = $('cap-text');
          // A CSS cubic-bezier evaluated in script, for motion driven frame by frame.
          const bezier = (x1, y1, x2, y2) => x => {
            const at = (a, b, s) => 3 * a * (1 - s) * (1 - s) * s + 3 * b * (1 - s) * s * s + s * s * s;
            let lo = 0, hi = 1;
            for (let k = 0; k < 24; k++) { const s = (lo + hi) / 2; if (at(x1, x2, s) < x) lo = s; else hi = s; }
            return at(y1, y2, (lo + hi) / 2);
          };
          // Motion tokens: every duration (ms), easing and size the player animates with.
          const M = {
            ease: 'cubic-bezier(.2,.7,.2,1)',
            travel: bezier(.3, .1, .25, 1), // launches briskly, settles gently into the receiver
            // A damped spring's impulse: up to the peak, a small undershoot, back to rest.
            spring: 'linear(' + Array.from({ length: 17 }, (_, k) => (Math.exp(-k / 4) * Math.sin(Math.PI * k / 8) / .4453).toFixed(3)) + ')',
            leadIn: 240, travelMin: 600, travelMax: 1000, travelPerPx: 2.8,
            dot: 4.5, grow: .1, absorb: .12, absorbR: 2,
            trailWindow: 90, trailMax: 36, trailShare: .3,
            trail: [[1.5, .2, 1], [2.5, .4, .62], [3.5, .65, .3]], // width, opacity, share of the tail
            pulse: 440, pulseScale: 1.12, arriveOpacity: .55, changeOpacity: .28,
            emit: 300, emitOpacity: .25, emitScale: 1.05,
            bump: 360, bumpScale: 1.035,
            glide: bezier(.35, 0, .15, 1), // a shape changing in place: eases out of rest and back into it
            morph: 480, draw: 420, edgeDraw: 360,
            enterAfterMorph: 240, enterAfterDraw: 200,
            text: 260, textOut: 160, captionOut: 180, captionIn: 260, tokenFade: 90,
            autoplay: 2300, afterJourney: 1000,
          };
          stage.setAttribute('viewBox', [S.x, S.y, S.w, S.h].join(' '));
          stage.style.maxWidth = S.w + 'px';
          if (!S.stepped) fig.classList.add('static');
          const layer = () => stage.appendChild(el('g', {}));
          // A live arrow is drawn again in its own layer, so it paints over resting arrows it crosses.
          const gBack = layer(), gGroups = layer(), gEdges = layer(), gLift = layer(), gLabels = layer(), gNodes = layer(), gFront = layer(), gTokens = layer();

          const marks = (S.marks || []).map(d => {
            const host = d.layer === 'front' ? gFront : gBack;
            const e = host.appendChild(el('g', { class: 'mark m-' + d.role + (d.halo ? ' halo' : '') }));
            const path = e.appendChild(el('path', { d: '' }));
            const text = e.appendChild(el('text', { x: d.x, y: d.y, dy: '.35em', 'text-anchor': d.anchor || 'start' }));
            // `placed` is false while the mark holds no position of its own, so it appears in place instead of travelling there.
            return { e, path, text, x: d.x, y: d.y, d: '', on: false, placed: false, ghosts: [], motions: [] };
          });

          const groups = S.groups.map(g => {
            const e = gGroups.appendChild(el('g', { class: 'group' }));
            if (g.w) e.append(el('rect', { x: g.x, y: g.y, width: g.w, height: g.h, rx: 8 }), el('text', { x: g.x + 14, y: g.y + 20 }, g.title));
            return e;
          });
          const edges = S.edges.map((d, k) => {
            const e = gEdges.appendChild(el('g', { class: 'edge ' + (d.solid ? 'solid' : 'dashed'), id: 'edge-' + k }));
            const direction = (side, linePath, headPaths) => {
              const group = e.appendChild(el('g', { class: 'direction ' + side }));
              const line = group.appendChild(el('path', { class: 'line', d: linePath }));
              if (d.solid) line.setAttribute('pathLength', 1);
              for (const headPath of headPaths) group.appendChild(el('path', { class: 'head', d: headPath }));
              return line;
            };
            const hi = direction('hi', d.lineHi, [d.headHi]), lo = direction('lo', d.lineLo, [d.headLo]);
            direction('both', d.lineBoth, [d.headHi, d.headLo]);
            direction('none', d.lineNone, []);
            const label = gLabels.appendChild(el('text', { class: 'elabel' + (d.inGroup ? ' in-group' : ''), x: d.lx, y: d.ly, dy: '.35em', 'text-anchor': d.anchor }));
            const ends = [];
            if (d.fromText) ends.push(gLabels.appendChild(el('text', { class: 'eend', x: d.fx, y: d.fy, dy: '.35em', 'text-anchor': d.fa || 'start' }, d.fromText)));
            if (d.toText) ends.push(gLabels.appendChild(el('text', { class: 'eend', x: d.tx, y: d.ty, dy: '.35em', 'text-anchor': d.ta || 'start' }, d.toText)));
            return { e, hi, lo, label, ends, lift: null };
          });
          const nodes = S.nodes.map(d => {
            const cls = 'node' + (d.kind ? ' shape-' + d.kind : '');
            const e = gNodes.appendChild(el('g', { class: cls, transform: 'translate(' + d.x + ',' + d.y + ')' }));
            const inner = e.appendChild(el('g', { class: 'inner' }));
            const ring = el('path', { class: 'ring', d: d.d });
            const shape = el('path', { class: 'shape', d: d.d });
            let label, tag, rowEls = [];
            if (d.kind === 'table') {
              const hw = d.w / 2, hh = d.h / 2, headerH = d.headerH, rowH = d.rowH;
              const titleY = -hh + headerH / 2;
              const sep = el('line', { class: 'tsep', x1: -hw, y1: -hh + headerH, x2: hw, y2: -hh + headerH });
              label = el('text', { class: 'label', 'text-anchor': 'middle', dy: '.35em', y: titleY });
              tag = el('text', { class: 'tag', 'text-anchor': 'middle', dy: '.35em', y: titleY + 10 });
              inner.append(shape, ring, sep);
              (d.rows || []).forEach((row, r) => {
                const ry = -hh + headerH + r * rowH;
                const rg = el('g', { class: 'trow' });
                rg.appendChild(el('rect', { class: 'trow-bg', x: -hw + 2, y: ry + 2, width: d.w - 4, height: rowH - 2, rx: 2 }));
                rg.appendChild(el('text', { class: 'tname', x: -hw + 12, y: ry + rowH / 2 + 1, dy: '.35em', 'text-anchor': 'start' }, row.name));
                if (row.type) rg.appendChild(el('text', { class: 'ttype', x: hw - 12, y: ry + rowH / 2 + 1, dy: '.35em', 'text-anchor': 'end' }, row.type));
                inner.appendChild(rg);
                rowEls.push(rg);
              });
              inner.append(label, tag);
            } else if (d.kind === 'start' || d.kind === 'end') {
              const lx = d.lx ?? 0, ly = d.ly ?? 0, la = d.la || 'middle';
              label = el('text', { class: 'label', 'text-anchor': la, dy: '.35em', x: lx, y: ly });
              tag = el('text', { class: 'tag', 'text-anchor': la, dy: '.35em', x: lx, y: ly });
              inner.append(shape);
              if (d.kind === 'end') inner.appendChild(el('circle', { class: 'end-core', r: 5, cx: 0, cy: 0 }));
              inner.append(ring, label, tag);
            } else {
              label = el('text', { class: 'label', 'text-anchor': 'middle', dy: '.35em', y: d.sink });
              tag = el('text', { class: 'tag', 'text-anchor': 'middle', dy: '.35em', y: d.sink + 10 });
              inner.append(shape, ring, label, tag);
            }
            return { e, inner, shape, ring, label, tag, x: d.x, y: d.y, kind: d.kind, ly: d.ly ?? 0, rowEls };
          });
          const stations = $('dots'), fill = $('fill');
          const dots = S.steps.map((step, i) => {
            const dot = stations.appendChild(document.createElement('button'));
            dot.className = 'dot';
            dot.setAttribute('aria-label', 'Step ' + (i + 1) + (step.title ? ': ' + step.title : ''));
            // A step without a title is known by its number.
            for (const [name, text] of [['title', step.title || String(i + 1)], ['num', String(i + 1)]]) {
              const span = dot.appendChild(document.createElement('span'));
              span.className = name;
              span.textContent = text;
            }
            dot.onclick = () => seek(i);
            return dot;
          });
          // Titles under the stations when every one fits its column, numbers otherwise. FlowScene decides the
          // same way when it reserves the caption's height, from the same width.
          const fitTitles = () => fig.classList.toggle('numbered', S.stepped && stations.clientWidth / S.steps.length - 8 < S.titleWidth);
          addEventListener('resize', fitTitles);
          fitTitles();

          let index = 0, activeTokens = null, timer = null, captionMotion, transitionDuration = 0;
          let markTween = null;
          const textMotions = new WeakMap();
          const pulses = new WeakMap();

          const PATH_TOK = /[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/g;
          function parsePath(d) {
            if (!d) return null;
            const tokens = d.match(PATH_TOK);
            if (!tokens) return null;
            const cmds = [], nums = [], fixed = [], slots = [];
            let cmd = '', arg = 0;
            for (const tok of tokens) {
              if (/[A-Za-z]/.test(tok)) {
                cmd = tok; arg = 0;
                cmds.push(cmd);
                slots.push(tok);
              } else {
                const v = Number(tok);
                if (!Number.isFinite(v)) return null;
                const isArcFlag = (cmd === 'A' || cmd === 'a') && (arg === 2 || arg === 3 || arg === 4);
                if (isArcFlag) {
                  cmds.push('F');
                  fixed.push(v);
                  slots.push(tok);
                } else {
                  cmds.push('#');
                  slots.push(nums.length);
                  nums.push(v);
                }
                arg = (cmd === 'A' || cmd === 'a') ? (arg + 1) % 7 : arg + 1;
              }
            }
            return { key: cmds.join(''), nums, fixed, slots };
          }
          function buildPath(spec, nums) {
            let out = '';
            for (let i = 0; i < spec.slots.length; i++) {
              const s = spec.slots[i];
              if (typeof s === 'number') {
                const r = Math.round(nums[s] * 100) / 100;
                out += (i > 0 ? ' ' : '') + (r === 0 ? '0' : r);
              } else {
                out += (i > 0 && !/[A-Za-z]/.test(s) ? ' ' : '') + s;
              }
            }
            return out;
          }
          // A pie slice turns about its center. Moving its corners in straight lines would pull it off the circle.
          const WEDGE = /^M([-\d.]+),([-\d.]+)L([-\d.]+),([-\d.]+)A([-\d.]+),[-\d.]+ 0 ([01]) 1 ([-\d.]+),([-\d.]+)Z$/;
          function parseWedge(d) {
            const found = WEDGE.exec(d);
            if (!found) return null;
            const [cx, cy, x1, y1, r, large, x2, y2] = found.slice(1).map(Number);
            const turn = 2 * Math.PI, angle = (x, y) => (Math.atan2(x - cx, cy - y) + turn) % turn;
            const start = angle(x1, y1);
            let sweep = (angle(x2, y2) - start + turn) % turn;
            if (!large && sweep > Math.PI + .1) sweep = 0; // an empty slice whose two corners round apart
            return { cx, cy, r, start, sweep };
          }
          function buildWedge(w) {
            const at = a => (w.cx + w.r * Math.sin(a)).toFixed(3) + ',' + (w.cy - w.r * Math.cos(a)).toFixed(3);
            return 'M' + w.cx + ',' + w.cy + 'L' + at(w.start) + 'A' + w.r + ',' + w.r + ' 0 ' + (w.sweep > Math.PI ? 1 : 0) + ' 1 ' +
                   at(w.start + w.sweep) + 'Z';
          }
          const mix = (a, b, u) => a + (b - a) * u;

          // A function from progress to path, or null when the two paths have no points in common to move.
          function pathBetween(from, to) {
            const a = parseWedge(from), b = parseWedge(to);
            if (a && b) {
              // An empty slice at the very end of the circle reads as angle 0.
              for (const [w, other] of [[a, b], [b, a]]) if (w.sweep < .001 && other.start - w.start > Math.PI) w.start += 2 * Math.PI;
              return u => buildWedge({ cx: b.cx, cy: b.cy, r: b.r, start: mix(a.start, b.start, u), sweep: mix(a.sweep, b.sweep, u) });
            }
            const p = parsePath(from), q = parsePath(to);
            if (!p || !q || p.key !== q.key || p.fixed.some((v, j) => v !== q.fixed[j])) return null;
            return u => buildPath(q, p.nums.map((v, j) => mix(v, q.nums[j], u)));
          }

          function placeText(m, x, y) {
            m.x = x; m.y = y;
            for (const t of [m.text, ...m.ghosts.filter(g => g.tagName === 'text')]) { t.setAttribute('x', x); t.setAttribute('y', y); }
          }

          // Leaves a fading copy of what an element showed, so a change is a cross-fade and never a blink.
          function leaveGhost(m, e, duration) {
            const ghost = e.cloneNode(true);
            ghost.classList.add('ghost');
            e.after(ghost);
            m.ghosts.push(ghost);
            ghost.animate([{ opacity: 1 }, { opacity: 0 }], { duration, easing: M.ease, fill: 'forwards' }).onfinish = () => ghost.remove();
          }

          function stopMark(m) {
            m.ghosts.forEach(g => g.remove());
            m.motions.forEach(a => a.cancel());
            m.ghosts = []; m.motions = [];
          }

          // Marks that stay move first. New lines then draw themselves, and other new marks appear after what they belong to.
          function updateMarks(states, animate) {
            markTween = null;
            const morphs = [], entering = [], newText = [];
            states.forEach((s, k) => {
              const m = marks[k];
              if (!m) return;
              stopMark(m);
              const enters = s.on && !m.on;
              m.on = s.on;
              m.e.style.transitionDelay = '';
              m.e.classList.toggle('enter', animate && enters);
              m.e.classList.toggle('off', !s.on);
              const moves = animate && m.placed;
              m.placed = s.on || !!s.d;
              // A mark that leaves keeps its look while it fades.
              const leaves = animate && !s.on;
              if (leaves && !s.d) return;
              if (!leaves) {
                m.e.classList.toggle('dim', s.dim);
                m.e.classList.toggle('active', s.active);
                if (s.tone) m.e.dataset.tone = s.tone; else delete m.e.dataset.tone;
              }
              const x = s.x ?? m.x, y = s.y ?? m.y, d = s.d || '';
              if (!leaves && m.text.textContent !== s.text) {
                if (moves && m.text.textContent) leaveGhost(m, m.text, M.textOut);
                if (moves && !enters && s.text) newText.push([m, !m.text.textContent]);
                m.text.textContent = s.text;
              }
              const path = moves && d !== m.d ? pathBetween(m.d, d) : null;
              const slides = moves && (x !== m.x || y !== m.y);
              if (enters && !path && !slides) entering.push([m, moves]);
              if (d !== m.d && !path) {
                if (moves && m.d) leaveGhost(m, m.path, M.text);
                m.d = d;
                m.path.setAttribute('d', d);
                if (moves && d) m.motions.push(m.path.animate([{ opacity: 0 }, { opacity: 1 }], { duration: M.text, easing: M.ease }));
              }
              if (path || slides) morphs.push({ m, path, d, fromX: m.x, fromY: m.y, x, y });
              if (!slides) placeText(m, x, y);
            });
            if (!animate) return;
            const wait = morphs.length ? M.enterAfterMorph : 0;
            // Changed text cross-fades at once. Text where there was none waits like any other new mark.
            for (const [m, wasEmpty] of newText) {
              m.motions.push(m.text.animate([{ fillOpacity: 0, strokeOpacity: 0 }, { fillOpacity: 1, strokeOpacity: 1 }],
                                            { duration: M.text, delay: wasEmpty ? wait : 0, easing: M.ease, fill: 'backwards' }));
            }
            const drawn = entering.filter(([m]) => m.d && m.e.classList.contains('m-line'));
            // A mark that already had its place, such as the tint of a cell, has no layout to wait for.
            const waitFor = known => known ? 0 : wait;
            for (const [m, known] of entering) {
              const first = /\bm-(line|bar|band|frame)\b/.test(m.e.getAttribute('class'));
              m.e.style.transitionDelay = waitFor(known) + (drawn.length && !first ? M.enterAfterDraw : 0) + 'ms';
            }
            // Measuring a line starts the pending transitions, so every delay is set by now.
            const lines = drawn.map(([m, known]) => {
              const length = m.path.getTotalLength();
              return { m, known, length, from: m.path.getPointAtLength(0), to: m.path.getPointAtLength(length) };
            });
            let last = 0;
            for (const line of lines) {
              // A line that starts where another new line ends waits for that one to arrive.
              let turn = 0;
              for (let at = line, before; turn < lines.length && (before = lines.find(l => l !== at && Math.hypot(l.to.x - at.from.x, l.to.y - at.from.y) < 1)); at = before) turn++;
              const delay = waitFor(line.known) + turn * M.enterAfterDraw, dash = line.length + ' ' + line.length;
              last = Math.max(last, delay + M.draw);
              line.m.motions.push(line.m.path.animate([{ strokeDasharray: dash, strokeDashoffset: line.length }, { strokeDasharray: dash, strokeDashoffset: 0 }],
                                                      { duration: M.draw, delay, easing: M.ease, fill: 'backwards' }));
            }
            if (morphs.length || drawn.length) transitionDuration = Math.max(M.morph, last, wait + M.enterAfterDraw + M.text);
            if (!morphs.length) return;
            const job = markTween = {}, startAt = performance.now();
            const tick = now => {
              if (markTween !== job) return;
              const raw = Math.min(1, Math.max(0, (now - startAt) / M.morph)), u = M.glide(raw);
              for (const item of morphs) {
                const m = item.m;
                if (item.path) m.path.setAttribute('d', m.d = raw < 1 ? item.path(u) : item.d);
                if (item.x !== item.fromX || item.y !== item.fromY) placeText(m, mix(item.fromX, item.x, u), mix(item.fromY, item.y, u));
              }
              if (raw < 1) requestAnimationFrame(tick); else markTween = null;
            };
            requestAnimationFrame(tick);
          }

          function updateText(e, text, animate, offset) {
            if (e.textContent === text) return;
            textMotions.get(e)?.cancel();
            e.textContent = text;
            if (animate && text) {
              // Fill and halo fade rather than opacity, which an edge label's dim and off states own.
              textMotions.set(e, e.animate([{ translate: '0 ' + offset + 'px', fillOpacity: 0, strokeOpacity: 0 },
                                            { translate: '0 0', fillOpacity: 1, strokeOpacity: 1 }], { duration: M.text, easing: M.ease }));
            }
          }

          function updateCaption(step, animate, direction) {
            if (captionTitle.textContent === step.title && captionText.textContent === step.caption) return;
            if (animate) {
              const current = captionMotion?.playState === 'running' ? getComputedStyle(caption) : null;
              const opacity = current ? Number(current.opacity) : 1;
              if (opacity > .25 && (captionTitle.textContent || captionText.textContent)) {
                const outgoing = caption.cloneNode(true);
                outgoing.removeAttribute('id');
                outgoing.querySelectorAll('[id]').forEach(e => e.removeAttribute('id'));
                outgoing.setAttribute('aria-hidden', 'true');
                caption.before(outgoing);
                outgoing.animate([{ opacity, translate: current?.translate ?? 'none' },
                                  { opacity: 0, translate: '0 ' + (-direction * 8) + 'px' }],
                                 { duration: M.captionOut, easing: M.ease, fill: 'forwards' }).onfinish = () => outgoing.remove();
              }
            }
            captionMotion?.cancel();
            captionTitle.textContent = step.title;
            captionText.textContent = step.caption;
            if (animate) {
              captionMotion = caption.animate([{ opacity: .2, translate: '0 ' + (direction * 8) + 'px' },
                                               { opacity: 1, translate: '0 0' }], { duration: M.captionIn, easing: M.ease });
            }
          }

          // A ring that spreads outward from the outline and fades.
          function pulse(ring, opacity, duration = M.pulse, spread = M.pulseScale) {
            pulses.get(ring)?.cancel();
            pulses.set(ring, ring.animate([{ opacity, scale: '1', strokeWidth: '2px' }, { opacity: 0, scale: String(spread), strokeWidth: '1px' }],
                                          { duration, easing: M.ease }));
          }

          // The receiver gives a little as a message lands. `scale` composes with the transform of the off state.
          function bump(n) {
            pulses.get(n.inner)?.cancel();
            pulses.set(n.inner, n.inner.animate([{ scale: '1' }, { scale: String(M.bumpScale) }], { duration: M.bump, easing: M.spring }));
          }

          function setLive(edge, on, isNew = false) {
            edge.e.classList.toggle('live', on);
            edge.label.classList.toggle('live', on);
            if (on && !edge.lift) {
              edge.lift = gLift.appendChild(el('use', { href: '#' + edge.e.id }));
              // The copy shows a finished arrow, so it stays clear while a new arrow below it draws itself.
              if (isNew) edge.lift.animate([{ opacity: 0 }, { opacity: 0, offset: .99 }, { opacity: 1 }], { duration: M.edgeDraw });
            }
            if (!on && edge.lift) { edge.lift.remove(); edge.lift = null; }
          }

          // The node whose outline is nearest a point: the sender, for the point where a message leaves.
          function nodeAt(p) {
            let best = null, bestDistance = Infinity;
            for (const n of nodes) {
              const b = n.box ??= n.shape.getBBox(), x = n.x + b.x, y = n.y + b.y;
              const distance = Math.hypot(Math.max(x - p.x, 0, p.x - x - b.width), Math.max(y - p.y, 0, p.y - y - b.height));
              if (distance < bestDistance) { best = n; bestDistance = distance; }
            }
            return best;
          }

          function senderNode(send) {
            if (send.from != null && nodes[send.from]) return nodes[send.from];
            const path = send.forward ? edges[send.edge].hi : edges[send.edge].lo;
            return nodeAt(path.getPointAtLength(send.forward ? 0 : path.getTotalLength()));
          }

          function updateNode(n, state, animate, direction, highlight) {
            const tonesChanged = (n.rowEls || []).some((rg, r) => (rg.dataset.tone || null) !== (state.rowTones?.[r] || null));
            const changed = n.label.textContent !== state.label || n.tag.textContent !== state.tag ||
                            (n.e.dataset.tone || null) !== (state.tone || null) || tonesChanged;
            if (state.tone) n.e.dataset.tone = state.tone; else delete n.e.dataset.tone;
            updateText(n.label, state.label, animate, direction * 4);
            updateText(n.tag, state.tag, animate, direction * 5);
            if (n.kind === 'start' || n.kind === 'end') {
              n.tag.setAttribute('y', state.label ? n.ly + 15 : n.ly);
              n.label.style.transform = '';
            } else {
              n.label.style.transform = state.tag ? 'translateY(-8px)' : '';
            }
            if (n.rowEls?.length) {
              n.rowEls.forEach((rg, r) => {
                const t = state.rowTones?.[r];
                if (t) rg.dataset.tone = t; else delete rg.dataset.tone;
              });
            }
            n.e.classList.toggle('active', state.active);
            if (animate && highlight && changed && state.on && !state.dim) pulse(n.ring, M.changeOpacity);
          }

          function go(i, animate) {
            const direction = i < index ? -1 : 1;
            index = i;
            const step = S.steps[index];
            transitionDuration = animate ? M.text : 0;
            updateCaption(step, animate, direction);
            // Without step text, VoiceOver reads the nodes (or marks) on show.
            const shown = step.nodes.filter(s => s.on && s.label).map(s => s.label);
            const shownMarks = shown.length ? [] : (step.marks || []).filter(s => s.on && s.text).map(s => s.text);
            const spoken = shown.length ? shown : shownMarks;
            stage.setAttribute('aria-label', [step.title, step.caption].filter(Boolean).join('. ') ||
                               (spoken.length ? 'Figure: ' + spoken.join(', ') : 'Figure'));
            if (activeTokens) {
              // Invalidating the group also cancels pending arrivals, so a rapid seek cannot
              // apply an old step's labels or status to the new picture.
              const outgoing = activeTokens;
              activeTokens = null;
              if (animate && outgoing.firstChild) {
                outgoing.animate([{ opacity: 1 }, { opacity: 0 }], M.tokenFade).onfinish = () => outgoing.remove();
              } else {
                outgoing.remove();
              }
            }
            nodes.forEach(n => { pulses.get(n.ring)?.cancel(); pulses.get(n.inner)?.cancel(); });
            step.groups.forEach((s, k) => { groups[k].classList.toggle('off', !s.on); groups[k].classList.toggle('dim', s.dim); });
            const receivers = new Set(animate ? step.sends.map(send => send.to) : []);
            const carriers = new Set(animate ? step.sends.map(send => send.edge) : []);
            // A sender lights at once; a receiver when its message lands.
            const senders = new Set(step.sends.map(send => nodes.indexOf(senderNode(send))));
            step.nodes.forEach((s, k) => {
              const n = nodes[k];
              n.e.classList.toggle('off', !s.on);
              n.e.classList.toggle('dim', s.dim);
              // Reveal the receiving node's result when its last message arrives.
              if (!receivers.has(k)) updateNode(n, s, animate, direction, true);
              else if (senders.has(k)) n.e.classList.toggle('active', s.active);
            });
            step.edges.forEach((s, k) => {
              const e = edges[k];
              const isNew = animate && s.on && e.e.classList.contains('off');
              e.e.classList.toggle('off', !s.on);
              e.e.classList.toggle('dim', s.dim);
              e.e.classList.toggle('at-hi', s.heads === 'hi');
              e.e.classList.toggle('at-lo', s.heads === 'lo');
              e.e.classList.toggle('at-both', s.heads === 'both');
              e.e.classList.toggle('at-none', s.heads === 'none');
              e.label.classList.toggle('off', !s.on);
              e.label.classList.toggle('dim', s.dim);
              e.ends.forEach(et => { et.classList.toggle('off', !s.on); et.classList.toggle('dim', s.dim); });
              // An arrow carrying a message lights up as the message leaves, not before.
              setLive(e, s.on && s.live && !carriers.has(k), isNew);
              updateText(e.label, s.label, animate, direction * 4);
            });
            if (marks.length) updateMarks(step.marks || [], animate && !stage.classList.contains('no-anim'));
            dots.forEach((dot, k) => {
              dot.classList.toggle('past', k < index);
              dot.classList.toggle('now', k === index);
              dot.classList.toggle('on', k === index);
              if (k === index) dot.setAttribute('aria-current', 'step'); else dot.removeAttribute('aria-current');
            });
            fill.style.width = (S.steps.length ? index / S.steps.length * 100 : 0) + '%';
            $('prev').disabled = index === 0;
            $('next').disabled = index === S.steps.length - 1;
            if (animate && step.sends.length) {
              const tokens = activeTokens = gTokens.appendChild(el('g', {}));
              const remaining = new Map();
              step.sends.forEach(send => remaining.set(send.to, (remaining.get(send.to) ?? 0) + 1));
              const startAt = performance.now() + M.leadIn; // Let new nodes and arrow directions settle before sending.
              let maxDuration = 0;
              step.sends.forEach(send => {
                const edge = edges[send.edge], path = send.forward ? edge.hi : edge.lo;
                const length = path.getTotalLength();
                const duration = Math.min(M.travelMax, Math.max(M.travelMin, length * M.travelPerPx));
                maxDuration = Math.max(maxDuration, duration);
                const sender = senderNode(send), receiver = nodes[send.to];
                travel(send, tokens, path, length, startAt, duration, () => {
                  setLive(edge, true);
                  // A faint ring as the sender emits, guarded so fan-out emits a single ring.
                  if (pulses.get(sender.ring)?.playState !== 'running') pulse(sender.ring, M.emitOpacity, M.emit, M.emitScale);
                }, () => {
                  const left = remaining.get(send.to) - 1;
                  remaining.set(send.to, left);
                  if (left === 0) updateNode(receiver, step.nodes[send.to], true, direction, false);
                  pulse(receiver.ring, M.arriveOpacity);
                  bump(receiver);
                });
              });
              transitionDuration = M.leadIn + maxDuration + Math.max(M.pulse, M.bump);
            }
          }

          // A tapering trail follows each message along the actual curve, in either direction. Its length
          // is the ground covered in the last moments, so it stretches mid-flight and vanishes on landing.
          // Messages in one step travel concurrently; each arrow lights as its message leaves, and each receiver responds as messages land.
          function travel(send, tokens, path, length, startAt, duration, depart, arrive) {
            const d = path.getAttribute('d'), longest = Math.min(M.trailMax, length * M.trailShare);
            const trails = M.trail.map(([width, opacity]) => tokens.appendChild(el('path', { class: 'message-trail', d,
              'stroke-width': width, 'stroke-opacity': opacity, 'stroke-dasharray': '0 ' + (length + 1), opacity: 0 })));
            const dot = tokens.appendChild(el('circle', { class: 'token', r: 0, opacity: 0 }));
            let departed = false;
            const tick = now => {
              if (tokens !== activeTokens) return;
              const t = (now - startAt) / duration;
              // Before the arrival check, so a first frame late enough to land still lights the arrow.
              if (t >= 0 && !departed) { departed = true; depart(); }
              if (t >= 1) {
                dot.remove();
                trails.forEach(trail => trail.remove());
                arrive();
                if (!tokens.firstChild) { tokens.remove(); activeTokens = null; }
                return;
              }
              if (t >= 0) {
                const u = M.travel(t), distance = u * length;
                const position = send.forward ? distance : length - distance;
                const tail = Math.min(longest, (u - M.travel(t - M.trailWindow / duration)) * length, length - distance);
                const p = path.getPointAtLength(position);
                // Grow out of the sender, then shrink into the receiver over the last stretch.
                const grow = Math.min(1, t / M.grow), absorb = Math.max(0, (t - 1 + M.absorb) / M.absorb);
                dot.setAttribute('cx', p.x);
                dot.setAttribute('cy', p.y);
                dot.setAttribute('r', absorb ? M.dot + (M.absorbR - M.dot) * absorb : M.dot * grow * (2 - grow));
                dot.setAttribute('opacity', 1 - absorb);
                trails.forEach((trail, k) => {
                  const part = tail * M.trail[k][2];
                  trail.setAttribute('stroke-dasharray', part + ' ' + (length + 1));
                  trail.setAttribute('stroke-dashoffset', -(send.forward ? position - part : position));
                  trail.setAttribute('opacity', 1 - absorb);
                });
              }
              requestAnimationFrame(tick);
            };
            requestAnimationFrame(tick);
          }

          function icon(playing) {
            // Drawn in the same 12-unit box as the chevrons and centred on its middle line, like them.
            $('play-icon').setAttribute('d', playing ? 'M3.3 2.5h2v7h-2zM6.7 2.5h2v7h-2z' : 'M3.5 2.2v7.6L9.8 6z');
            $('play').setAttribute('aria-label', playing ? 'Pause' : 'Play');
          }
          function stop() {
            if (timer === null) return;
            clearTimeout(timer);
            timer = null;
            icon(false);
          }
          function seek(i) {
            stop();
            const target = Math.max(0, Math.min(S.steps.length - 1, i));
            if (target !== index) go(target, true);
          }
          function start() {
            if (index === S.steps.length - 1) go(0, true);
            icon(true);
            const wait = () => Math.max(M.autoplay, transitionDuration + M.afterJourney);
            const advance = () => {
              if (index >= S.steps.length - 1) { stop(); return; }
              go(index + 1, true);
              timer = setTimeout(advance, wait());
            };
            timer = setTimeout(advance, wait());
          }
          $('prev').onclick = () => seek(index - 1);
          $('next').onclick = () => seek(index + 1);
          $('play').onclick = () => { timer ? stop() : start(); };
          document.addEventListener('keydown', e => {
            if (!S.stepped) return;
            if (e.key === 'ArrowRight') { seek(index + 1); e.preventDefault(); }
            if (e.key === 'ArrowLeft') { seek(index - 1); e.preventDefault(); }
            // A focused button takes Space as a press, as it should.
            if (e.key === ' ' && !e.target.closest?.('button')) { timer ? stop() : start(); e.preventDefault(); }
          });

          window.flotion = { count: S.steps.length, go: seek, index: () => index };
          icon(false);
          stage.classList.add('no-anim');
          go(0, false);
          stage.getBoundingClientRect();
          stage.classList.remove('no-anim');
        })();
        """#

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
