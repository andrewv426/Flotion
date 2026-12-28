extension DiagramTemplate {
    static let flowPlayerMarks = #"""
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
          function leaveGhost(m, e, duration, tone) {
            const ghost = e.cloneNode(true);
            ghost.classList.add('ghost');
            // The mark already wears its new color; what leaves keeps the old one.
            if (tone) ghost.dataset.tone = tone;
            else ['--tone', '--area'].forEach(name => ghost.style.setProperty(name, 'initial'));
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
              const oldTone = m.e.dataset.tone;
              if (leaves && !s.d) return;
              if (!leaves) {
                m.e.classList.toggle('dim', s.dim);
                m.e.classList.toggle('active', s.active);
                setTone(m.e, s.tone);
              }
              const x = s.x ?? m.x, y = s.y ?? m.y, d = s.d || '';
              if (!leaves && m.text.textContent !== s.text) {
                if (moves && m.text.textContent) leaveGhost(m, m.text, M.textOut, oldTone);
                if (moves && !enters && s.text) newText.push([m, !m.text.textContent]);
                m.text.textContent = s.text;
              }
              const path = moves && d !== m.d ? pathBetween(m.d, d) : null;
              const slides = moves && (x !== m.x || y !== m.y);
              if (enters && !path && !slides) entering.push([m, moves]);
              if (d !== m.d && !path) {
                if (moves && m.d) leaveGhost(m, m.path, M.text, oldTone);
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
        """#
}
