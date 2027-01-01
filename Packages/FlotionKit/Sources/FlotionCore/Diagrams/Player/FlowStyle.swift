extension DiagramTemplate {
    static let flowStyle = #"""
        body { overflow: hidden; padding: 0 \#(Int(flowBleed))px; }
        .fig { outline: none; height: 100%; display: flex; flex-direction: column; --motion-ease: cubic-bezier(.2,.7,.2,1); }
        .stage { flex: none; display: block; margin: 0 auto; width: 100%; height: auto; overflow: visible; -webkit-user-select: none; user-select: none; }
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
        /* One palette of roles for nodes, table rows, arrows and marks. */
        [data-tone="accent"] { --tone: var(--fl-accent); --area: var(--fl-area-accent); }
        [data-tone="good"] { --tone: var(--fl-good); --area: var(--fl-area-good); }
        [data-tone="warn"] { --tone: var(--fl-warn); --area: var(--fl-area-warn); }
        [data-tone="bad"] { --tone: var(--fl-bad); --area: var(--fl-area-bad); }
        [data-tone="muted"] { --tone: var(--fl-muted); --area: var(--fl-area-muted); }
        [data-tone="n1"] { --area: var(--fl-n1); }
        [data-tone="n2"] { --area: var(--fl-n2); }
        [data-tone="n3"] { --area: var(--fl-n3); }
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
        .edge[data-tone] .line { stroke: var(--tone); stroke-width: 1.75; }
        .edge[data-tone] .head { fill: var(--tone); stroke: var(--tone); }
        .elabel { fill: var(--fl-muted); font-size: 12px; font-weight: 500; paint-order: stroke; stroke: var(--fl-bg);
                  stroke-width: 5px; stroke-linejoin: round; transition: opacity .26s var(--motion-ease), fill .18s ease; }
        .elabel.live { fill: var(--fl-accent); }
        .elabel[data-tone] { fill: var(--tone); }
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
        .m-axis path { fill: none; stroke: var(--fl-line); stroke-width: 1.25; stroke-linecap: round; }
        .m-grid path { fill: none; stroke: var(--fl-rule); stroke-width: 1; }
        .m-tick path { fill: none; stroke: var(--fl-line); stroke-width: 1; }
        .m-tick text { fill: var(--fl-muted); font-size: 12px; font-variant-numeric: tabular-nums; }
        .m-area path { fill: var(--area, var(--fl-n2)); stroke: var(--fl-bg); stroke-width: 1.1; stroke-linejoin: round; }
        .m-area.active[data-tone]:not([data-tone="n1"]):not([data-tone="n2"]):not([data-tone="n3"]):not([data-tone="muted"]) path {
          stroke: var(--fl-bg);
        }
        .m-band path { fill: var(--area, var(--fl-n2)); stroke: none; }
        /* Bars are opaque tints of the band tones, so grid and `at` lines behind a bar do not show through it. */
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

        /* Lens answer line (still figures) and caption swap (stepped figures). */
        .foot { flex: none; margin-top: 12px; display: flex; gap: 8px; align-items: flex-start; min-height: 25px; }
        .foot[hidden] { display: none; }
        .ans { margin: 0; font-size: 14px; line-height: 21px; color: var(--fl-text); font-variant-numeric: tabular-nums; flex: 1; }
        .ans.hint { color: var(--fl-muted); }
        .ans-copy { position: absolute; top: 0; left: 0; right: 0; font-size: 14px; line-height: 21px; color: var(--fl-text); font-variant-numeric: tabular-nums; }
        .ans-copy[hidden] { display: none; }
        .ans-lead { font-weight: 600; margin-right: .5em; }
        .ans-lead:empty { margin: 0; }
        .fig.lens-showing #caption { opacity: 0; pointer-events: none; }

        /* Lens lighting uses its own data-lens attribute and never mutates dim/active/off/data-tone. */
        .lens-layer, .lens-layer * { pointer-events: none; }
        .lens-hit { fill: transparent; stroke: none; cursor: pointer; outline: none; }
        .lens-hit:focus-visible { stroke: var(--fl-accent); stroke-width: 2; stroke-dasharray: none; }
        .lens-hit.off { pointer-events: none; }

        /* While any part is lit, author accent rests neutral so blue marks what is lit; good/warn/bad keep their colors. */
        .stage[data-lens-on] .node[data-tone="accent"]:not([data-lens="lit"]) .shape { stroke: var(--fl-line); }
        .stage[data-lens-on] .node[data-tone="accent"]:not([data-lens="lit"]) .tag { fill: var(--fl-muted); }
        .stage[data-lens-on] .node.shape-start[data-tone="accent"]:not([data-lens="lit"]) .shape { fill: var(--fl-muted); stroke: var(--fl-muted); }
        .stage[data-lens-on] .node.shape-end[data-tone="accent"]:not([data-lens="lit"]) .end-core { fill: var(--fl-muted); }
        .stage[data-lens-on] .edge[data-tone="accent"]:not([data-lens="lit"]) .line { stroke: var(--fl-line); stroke-width: 1.25; }
        .stage[data-lens-on] .edge[data-tone="accent"]:not([data-lens="lit"]) .head { fill: var(--fl-line); stroke: var(--fl-line); }
        .stage[data-lens-on] .elabel[data-tone="accent"]:not([data-lens="lit"]) { fill: var(--fl-muted); }
        .stage[data-lens-on] .trow[data-tone="accent"]:not([data-lens="lit"]) .trow-bg { fill: transparent; }
        .stage[data-lens-on] .trow[data-tone="accent"]:not([data-lens="lit"]) .tname { fill: var(--fl-text); font-weight: 400; }
        .stage[data-lens-on] .trow[data-tone="accent"]:not([data-lens="lit"]) .ttype { fill: var(--fl-muted); }
        .stage[data-lens-on] .edge.live:not([data-lens="lit"]) .line { stroke: var(--fl-line); stroke-width: 1.25; }
        .stage[data-lens-on] .edge.live:not([data-lens="lit"]) .head { fill: var(--fl-line); stroke: var(--fl-line); }
        .stage[data-lens-on] .elabel.live:not([data-lens="lit"]) { fill: var(--fl-muted); }

        :not(.off)[data-lens="away"] { opacity: .28; }
        :not(.off)[data-lens="lit"] { opacity: 1; }
        .node[data-lens="lit"] .shape { stroke: var(--fl-accent); fill: var(--fl-accent-wash); }
        .node[data-lens="lit"] .label, .node[data-lens="lit"] .tag { fill: var(--fl-accent); }
        .node.shape-start[data-lens="lit"] .shape { fill: var(--fl-accent); stroke: var(--fl-accent); }
        .node.shape-end[data-lens="lit"] .end-core { fill: var(--fl-accent); }
        .node[data-lens="lit"][data-tone="good"] .shape, .node[data-lens="lit"][data-tone="warn"] .shape, .node[data-lens="lit"][data-tone="bad"] .shape { stroke: var(--tone); fill: var(--area); }
        .node[data-lens="lit"][data-tone="good"] .label, .node[data-lens="lit"][data-tone="warn"] .label, .node[data-lens="lit"][data-tone="bad"] .label,
        .node[data-lens="lit"][data-tone="good"] .tag, .node[data-lens="lit"][data-tone="warn"] .tag, .node[data-lens="lit"][data-tone="bad"] .tag { fill: var(--tone); }
        .node.shape-start[data-lens="lit"][data-tone="good"] .shape, .node.shape-start[data-lens="lit"][data-tone="warn"] .shape, .node.shape-start[data-lens="lit"][data-tone="bad"] .shape { fill: var(--tone); stroke: var(--tone); }
        .node.shape-end[data-lens="lit"][data-tone="good"] .end-core, .node.shape-end[data-lens="lit"][data-tone="warn"] .end-core, .node.shape-end[data-lens="lit"][data-tone="bad"] .end-core { fill: var(--tone); }

        .node[data-lens="lit-host"] .shape { stroke: var(--fl-accent); }
        .node[data-lens="lit-host"] .label { fill: var(--fl-accent); }
        .trow[data-lens="lit"] .trow-bg { fill: var(--fl-area-accent); }
        .trow[data-lens="lit"] .tname { fill: var(--fl-accent); font-weight: 500; }
        .trow[data-lens="lit"] .ttype { fill: var(--fl-accent); opacity: .82; }
        .trow[data-lens="lit"][data-tone="good"] .trow-bg, .trow[data-lens="lit"][data-tone="warn"] .trow-bg, .trow[data-lens="lit"][data-tone="bad"] .trow-bg { fill: var(--area); }
        .trow[data-lens="lit"][data-tone="good"] .tname, .trow[data-lens="lit"][data-tone="warn"] .tname, .trow[data-lens="lit"][data-tone="bad"] .tname,
        .trow[data-lens="lit"][data-tone="good"] .ttype, .trow[data-lens="lit"][data-tone="warn"] .ttype, .trow[data-lens="lit"][data-tone="bad"] .ttype { fill: var(--tone); }
        .trow[data-lens="away"] { opacity: .28; }

        .edge[data-lens="lit"] .line { stroke: var(--fl-accent); stroke-width: 1.75; }
        .edge[data-lens="lit"] .head { fill: var(--fl-accent); stroke: var(--fl-accent); }
        .edge[data-lens="lit"][data-tone="good"] .line, .edge[data-lens="lit"][data-tone="warn"] .line, .edge[data-lens="lit"][data-tone="bad"] .line { stroke: var(--tone); }
        .edge[data-lens="lit"][data-tone="good"] .head, .edge[data-lens="lit"][data-tone="warn"] .head, .edge[data-lens="lit"][data-tone="bad"] .head { fill: var(--tone); stroke: var(--tone); }
        .elabel[data-lens="lit"] { fill: var(--fl-accent); }
        .elabel[data-lens="lit"][data-tone="good"], .elabel[data-lens="lit"][data-tone="warn"], .elabel[data-lens="lit"][data-tone="bad"] { fill: var(--tone); }
        .eend[data-lens="lit"] { fill: var(--fl-accent); }
        .group[data-lens="lit"] rect { stroke: var(--fl-accent); }
        .group[data-lens="lit"] text { fill: var(--fl-accent); }

        @media (prefers-reduced-motion: reduce) { .fill, .controls button { transition: none; } }
        """#
}
