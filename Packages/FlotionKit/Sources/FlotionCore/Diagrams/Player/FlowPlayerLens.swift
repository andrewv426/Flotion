extension DiagramTemplate {
    /// Shared pointing, keeping, tool and answer-line layer.
    /// Lighting uses `data-lens` and `gLens` only, never touching `dim`, `active`, `off` or `data-tone`.
    static let flowPlayerLens = #"""
          const L = S.lens || null;
          let lensState = { kind: 'rest' };
          let lensDismissed = null;
          let lensInside = false, lensLeaving = 0, lensTouched = [], lensPressed = [], lensFocusIdx = 0, lensDropped = -999;
          const lensHits = [];
          const partByKey = new Map();
          // A tool may use the player's `M`, `el`, `gLens`, `S` and `viewBox` names only inside its own `show`/`release`/`probe`/`pick`/`grab`/`drag`/`drop`/`key` hooks.
          const toolObj = typeof flowTool !== 'undefined' ? flowTool : null;

          if (L) {
            if (!S.stepped) foot.hidden = false;
            L.parts.forEach((p, idx) => partByKey.set(p.key, idx));
          }

          function svgPoint(e) {
            const r = stage.getBoundingClientRect();
            const rw = r.width || 1, rh = r.height || 1;
            return [(e.clientX - r.left) * S.w / rw + S.x, (e.clientY - r.top) * S.h / rh + S.y];
          }

          function isRefOn(ref) {
            const step = S.steps[index];
            if (!step || !ref) return false;
            const kind = ref[0];
            if (kind === 'n') return !!step.nodes[ref[1]]?.on;
            if (kind === 'e') return !!step.edges[ref[1]]?.on;
            if (kind === 'g') return !!step.groups[ref[1]]?.on;
            if (kind === 'm') return !!step.marks?.[ref[1]]?.on;
            if (kind === 'r') return !!step.nodes[ref[1]]?.on;
            return false;
          }

          function isPartOn(part) {
            if (!part) return false;
            const primary = part.own[0];
            if (primary && primary[0] === 'e') {
              if (!isRefOn(primary)) return false;
              const eState = S.steps[index]?.edges[primary[1]];
              return !!(eState && eState.label && eState.label.trim());
            }
            return part.own.some(isRefOn);
          }

          function sayFor(partIdx) {
            if (!L) return { lead: '', body: '' };
            for (let s = index; s >= 0; s--) {
              const row = S.steps[s]?.says;
              if (row && row[partIdx] != null) return row[partIdx];
            }
            const p = L.parts[partIdx];
            return p ? { lead: p.name, body: '' } : { lead: '', body: '' };
          }

          function setAnswer(lead, body, isHint) {
            if (!L) return;
            if (!S.stepped) {
              ans.classList.toggle('hint', !!isHint);
              ansLead.textContent = isHint ? '' : (lead || '');
              ansBody.textContent = body || '';
            } else if (isHint || (!lead && !body)) {
              fig.classList.remove('lens-showing');
              stepAns.hidden = true;
              stepAnsLead.textContent = '';
              stepAnsBody.textContent = '';
              caption.removeAttribute('aria-hidden');
            } else {
              fig.classList.add('lens-showing');
              stepAns.hidden = false;
              stepAnsLead.textContent = lead || '';
              stepAnsBody.textContent = body || '';
              caption.setAttribute('aria-hidden', 'true');
            }
          }

          function clearLensDOM() {
            for (const item of lensTouched) item.removeAttribute('data-lens');
            lensTouched = [];
            for (const hit of lensPressed) hit.setAttribute('aria-pressed', 'false');
            lensPressed = [];
            stage.removeAttribute('data-lens-on');
            gLens.replaceChildren();
          }

          function markLens(target, value) {
            if (!target || target.classList.contains('off')) return;
            target.setAttribute('data-lens', value);
            lensTouched.push(target);
          }

          function shownPart() {
            if (lensState.kind === 'pointing') return lensState.part;
            if (lensState.kind === 'kept') {
              if (lensState.pointing !== null) return lensState.pointing;
              return lensState.parts.length ? lensState.parts[0] : null;
            }
            return null;
          }

          function applyLens() {
            if (!L) return;
            clearLensDOM();
            if (toolObj) toolObj.release?.();
            if (lensState.kind === 'kept') {
              for (const pIdx of lensState.parts) {
                const hit = lensHits[pIdx];
                if (hit) { hit.setAttribute('aria-pressed', 'true'); lensPressed.push(hit); }
              }
            }
            const shown = shownPart();
            if (shown === null || !L.parts[shown] || !isPartOn(L.parts[shown])) {
              const showHint = !S.stepped && lensState.kind === 'rest' && (lensInside || (typeof matchMedia === 'function' && matchMedia('(hover: none)').matches));
              setAnswer('', showHint ? L.hint : '', true);
              return;
            }

            if (toolObj && toolObj.show?.({ state: lensState, shown })) {
              const say = sayFor(shown);
              setAnswer(say.lead, say.body, false);
              return;
            }

            // Walk direct `before` links with cycle guard to light the whole path into `shown`.
            const litNodes = new Set(), litEdges = new Set(), litGroups = new Set(), litMarks = new Set();
            const directNodes = new Set();
            const litRows = new Map();
            const addOwn = (part, isDirect) => {
              for (const r of part.own) {
                const k = r[0];
                if (k === 'n') { litNodes.add(r[1]); if (isDirect) directNodes.add(r[1]); }
                else if (k === 'e') litEdges.add(r[1]);
                else if (k === 'g') litGroups.add(r[1]);
                else if (k === 'm') litMarks.add(r[1]);
                else if (k === 'r') {
                  let set = litRows.get(r[1]);
                  if (!set) litRows.set(r[1], set = new Set());
                  set.add(r[2]);
                }
              }
            };
            const seen = new Set([shown]);
            const queue = [shown];
            addOwn(L.parts[shown], true);
            while (queue.length) {
              const cur = L.parts[queue.shift()];
              for (const link of cur.before) {
                if (link.via && !isRefOn(link.via)) continue;
                const nextPart = L.parts[link.part];
                if (!nextPart || !isPartOn(nextPart)) continue;
                if (link.via) {
                  if (link.via[0] === 'e') litEdges.add(link.via[1]);
                  else if (link.via[0] === 'm') litMarks.add(link.via[1]);
                }
                if (!seen.has(link.part)) {
                  seen.add(link.part);
                  addOwn(nextPart, false);
                  queue.push(link.part);
                }
              }
            }

            stage.setAttribute('data-lens-on', '1');
            const step = S.steps[index];
            for (let i = 0; i < nodes.length; i++) {
              if (!step.nodes[i]?.on) continue;
              const n = nodes[i];
              const rowSet = litRows.get(i);
              if (rowSet && !directNodes.has(i)) {
                markLens(n.e, 'lit-host');
                n.rowEls.forEach((rg, r) => markLens(rg, rowSet.has(r) ? 'lit' : 'away'));
              } else {
                markLens(n.e, litNodes.has(i) ? 'lit' : 'away');
              }
            }
            for (let i = 0; i < edges.length; i++) {
              if (!step.edges[i]?.on) continue;
              const e = edges[i];
              const lit = litEdges.has(i);
              markLens(e.e, lit ? 'lit' : 'away');
              markLens(e.label, lit ? 'lit' : 'away');
              e.ends.forEach(et => markLens(et, lit ? 'lit' : 'away'));
              if (lit) gLens.appendChild(el('use', { href: '#' + e.e.id }));
            }
            for (let i = 0; i < groups.length; i++) {
              if (!step.groups[i]?.on) continue;
              markLens(groups[i], litGroups.has(i) ? 'lit' : 'away');
            }
            for (let i = 0; i < marks.length; i++) {
              if (!step.marks?.[i]?.on) continue;
              markLens(marks[i].e, litMarks.has(i) ? 'lit' : 'away');
            }

            const say = sayFor(shown);
            setAnswer(say.lead, say.body, false);
          }

          function buildLensHits() {
            if (!L) return;
            const order = { g: 0, e: 1, n: 2, r: 3, m: 4 };
            const items = L.parts.map((part, idx) => ({ part, idx, rank: order[part.own[0]?.[0]] ?? 5 }));
            items.sort((a, b) => a.rank - b.rank || a.idx - b.idx);
            for (const { part, idx } of items) {
              let hit;
              const primary = part.own[0];
              if (part.hit) {
                hit = el('rect', {
                  class: 'lens-hit',
                  x: part.hit.x, y: part.hit.y, width: part.hit.w, height: part.hit.h, rx: 4,
                  'data-k': part.key, 'data-part': String(idx), role: 'button', tabindex: '-1',
                  'aria-label': part.name, 'aria-pressed': 'false',
                });
              } else if (primary && primary[0] === 'n' && nodes[primary[1]]) {
                const d = S.nodes[primary[1]];
                hit = el('path', {
                  class: 'lens-hit',
                  d: d.d, transform: 'translate(' + d.x + ',' + d.y + ')',
                  'data-k': part.key, 'data-part': String(idx), role: 'button', tabindex: '-1',
                  'aria-label': part.name, 'aria-pressed': 'false',
                });
              } else {
                continue;
              }
              gHits.appendChild(hit);
              lensHits[idx] = hit;
            }
          }

          function syncLensHits(resetFocus) {
            if (!L) return;
            if (resetFocus) lensDismissed = null;
            const active = [];
            L.parts.forEach((part, idx) => {
              const hit = lensHits[idx];
              if (!hit) return;
              const on = isPartOn(part);
              hit.classList.toggle('off', !on);
              hit.setAttribute('aria-label', sayFor(idx).lead);
              if (lensState.kind !== 'kept' || !lensState.parts.includes(idx)) hit.setAttribute('aria-pressed', 'false');
              if (on) active.push(idx);
              hit.setAttribute('tabindex', '-1');
            });
            if (active.length) {
              if (resetFocus || !active.includes(lensFocusIdx)) lensFocusIdx = active[0];
              lensHits[lensFocusIdx]?.setAttribute('tabindex', '0');
            }
          }

          function activePartIndices() {
            if (!L) return [];
            const out = [];
            for (let i = 0; i < L.parts.length; i++) if (lensHits[i] && isPartOn(L.parts[i])) out.push(i);
            return out;
          }

          function enterPlaying() {
            if (!L) return;
            clearTimeout(lensLeaving); lensLeaving = 0;
            lensState = { kind: 'playing', run: 'steps' };
            applyLens();
          }

          function leavePlaying() {
            if (!L || lensState.kind !== 'playing') return;
            lensState = { kind: 'rest' };
            applyLens();
          }

          function pointPart(idx) {
            if (!L || idx == null || !L.parts[idx] || !isPartOn(L.parts[idx])) return false;
            lensDismissed = null;
            clearTimeout(lensLeaving); lensLeaving = 0;
            if (lensState.kind === 'playing' || lensState.kind === 'dragging') return false;
            if (lensState.kind === 'kept') {
              if (lensState.pointing === idx) return true;
              lensState = { kind: 'kept', parts: lensState.parts, pointing: idx };
            } else {
              if (lensState.kind === 'pointing' && lensState.part === idx) return true;
              lensState = { kind: 'pointing', part: idx };
            }
            applyLens();
            return true;
          }

          function unpointLens() {
            if (!L) return;
            clearTimeout(lensLeaving);
            const hasPoint = lensState.kind === 'pointing' || (lensState.kind === 'kept' && lensState.pointing !== null);
            if (!hasPoint) return;
            lensLeaving = setTimeout(() => {
              lensLeaving = 0;
              if (lensState.kind === 'pointing') lensState = { kind: 'rest' };
              else if (lensState.kind === 'kept') lensState = { kind: 'kept', parts: lensState.parts, pointing: null };
              applyLens();
            }, M.letGo);
          }

          function pickPart(idx) {
            if (!L || idx == null || !L.parts[idx] || !isPartOn(L.parts[idx])) return false;
            lensDismissed = null;
            clearTimeout(lensLeaving); lensLeaving = 0;
            if (lensState.kind === 'playing') stop();
            if (lensHits[idx]) {
              lensHits[lensFocusIdx]?.setAttribute('tabindex', '-1');
              lensFocusIdx = idx;
              lensHits[idx].setAttribute('tabindex', '0');
            }
            if (toolObj && toolObj.pick?.(idx)) { applyLens(); return true; }
            if (lensState.kind === 'kept' && lensState.parts.length === 1 && lensState.parts[0] === idx) {
              lensState = { kind: 'rest' };
            } else {
              lensState = { kind: 'kept', parts: [idx], pointing: null };
            }
            applyLens();
            return true;
          }

          function releaseLens() {
            if (!L) return;
            lensDismissed = null;
            clearTimeout(lensLeaving); lensLeaving = 0;
            if (lensState.kind === 'playing') { stop(); return; }
            if (lensState.kind === 'rest') {
              applyLens();
              return;
            }
            lensState = { kind: 'rest' };
            applyLens();
          }

          function onLensScroll() {
            if (!L) return;
            lensDismissed = null;
            clearTimeout(lensLeaving); lensLeaving = 0;
            lensInside = false;
            if (lensState.kind === 'pointing') {
              lensState = { kind: 'rest' };
              applyLens();
            } else if (lensState.kind === 'kept' && lensState.pointing !== null) {
              lensState = { kind: 'kept', parts: lensState.parts, pointing: null };
              applyLens();
            } else if (lensState.kind === 'rest') {
              applyLens();
            }
          }

          function partIndexFromEvent(e) {
            const hit = e.target?.closest?.('[data-part]');
            if (!hit || !stage.contains(hit) || hit.classList.contains('off')) return null;
            return Number(hit.dataset.part);
          }

          function probeEvent(e) {
            const raw = partIndexFromEvent(e);
            if (!toolObj?.probe) return raw;
            const probed = toolObj.probe(svgPoint(e), raw === null ? null : L?.parts[raw]?.key ?? null);
            if (probed == null) return null;
            if (typeof probed === 'number') return probed;
            return partByKey.get(probed) ?? null;
          }

          function lensStateObj() {
            const shown = shownPart();
            const say = shown !== null ? sayFor(shown) : null;
            const hintShowing = !S.stepped && lensState.kind === 'rest' && ans.classList.contains('hint') && !!ansBody.textContent;
            const base = { kind: lensState.kind };
            if (lensState.kind === 'pointing') {
              base.part = lensState.part;
              base.key = L?.parts[lensState.part]?.key ?? null;
            } else if (lensState.kind === 'kept') {
              base.parts = lensState.parts.slice();
              base.keys = lensState.parts.map(i => L?.parts[i]?.key ?? null);
              base.pointing = lensState.pointing;
            }
            base.lead = say ? say.lead : '';
            base.body = say ? say.body : (hintShowing ? ansBody.textContent : '');
            base.hint = hintShowing;
            return base;
          }

          if (L) {
            buildLensHits();
            fig.addEventListener('pointerenter', () => {
              lensInside = true;
              if (lensState.kind === 'rest') applyLens();
            });
            fig.addEventListener('pointerleave', () => {
              lensInside = false;
              lensDismissed = null;
              unpointLens();
              if (lensState.kind === 'rest') applyLens();
            });
            fig.addEventListener('pointermove', () => {
              if (!lensInside) {
                lensInside = true;
                if (lensState.kind === 'rest') applyLens();
              }
            });
            // Parts never take focus from the mouse; keep focus on `fig` so arrows and Space control steps.
            stage.addEventListener('mousedown', e => {
              if (e.target?.closest?.('[data-part]') || e.target === stage) {
                e.preventDefault();
                fig.focus?.({ preventScroll: true });
              }
            });
            stage.addEventListener('pointerdown', e => {
              if (!toolObj?.grab) return;
              if (toolObj.grab(svgPoint(e), e)) {
                if (lensState.kind === 'playing') stop();
                clearTimeout(lensLeaving); lensLeaving = 0;
                lensState = { kind: 'dragging', ring: true };
                stage.setPointerCapture?.(e.pointerId);
                e.preventDefault();
                applyLens();
              }
            });
            stage.addEventListener('pointerleave', e => {
              if (lensState.kind === 'dragging' || e.pointerType === 'touch') return;
              lensDismissed = null;
              unpointLens();
            });
            stage.addEventListener('pointermove', e => {
              if (lensState.kind === 'dragging') {
                toolObj?.drag?.(svgPoint(e), e);
                return;
              }
              if (e.pointerType === 'touch') return;
              const idx = probeEvent(e);
              if (idx === null) {
                lensDismissed = null;
                unpointLens();
              } else if (idx !== lensDismissed) {
                pointPart(idx);
              }
            });
            for (const type of ['pointerup', 'pointercancel']) {
              stage.addEventListener(type, () => {
                if (lensState.kind !== 'dragging') return;
                if (toolObj?.drop?.()) lensDropped = performance.now();
                lensState = { kind: 'rest' };
                applyLens();
              });
            }
            fig.addEventListener('click', e => {
              if (e.target?.closest?.('button') || performance.now() - lensDropped < 60) return;
              const idx = stage.contains(e.target) ? probeEvent(e) : null;
              if (idx === null) releaseLens();
              else pickPart(idx);
            });
            stage.addEventListener('focusin', e => {
              const idx = partIndexFromEvent(e);
              if (idx !== null) {
                lensHits[lensFocusIdx]?.setAttribute('tabindex', '-1');
                lensFocusIdx = idx;
                lensHits[idx]?.setAttribute('tabindex', '0');
                pointPart(idx);
              }
            });
            stage.addEventListener('focusout', e => {
              if (e.target?.closest?.('[data-part]')) unpointLens();
            });
            document.addEventListener('keydown', e => {
              if (e.key !== 'Escape' || lensState.kind === 'rest') return;
              const cur = shownPart();
              releaseLens();
              lensDismissed = cur;
              e.preventDefault();
              e.stopPropagation();
            });
            fig.addEventListener('keydown', e => {
              if (toolObj?.key?.(e)) { e.preventDefault(); e.stopPropagation(); return; }
              const idx = partIndexFromEvent(e);
              if (idx === null) return;
              if (e.key === 'Enter' || e.key === ' ') {
                e.preventDefault(); e.stopPropagation();
                pickPart(idx);
                return;
              }
              if (e.key === 'ArrowRight' || e.key === 'ArrowDown' || e.key === 'ArrowLeft' || e.key === 'ArrowUp') {
                const active = activePartIndices();
                if (!active.length) return;
                const pos = active.indexOf(idx);
                const delta = (e.key === 'ArrowRight' || e.key === 'ArrowDown') ? 1 : -1;
                const next = active[(pos + delta + active.length) % active.length];
                lensHits[lensFocusIdx]?.setAttribute('tabindex', '-1');
                lensFocusIdx = next;
                lensHits[next]?.setAttribute('tabindex', '0');
                lensHits[next]?.focus();
                pointPart(next);
                e.preventDefault(); e.stopPropagation();
              }
            });
          }

          const lensApi = {
            point: key => { const idx = partByKey.get(key); return idx === undefined ? false : pointPart(idx); },
            pick: key => {
              if (key == null) { releaseLens(); return true; }
              const idx = partByKey.get(key);
              return idx === undefined ? false : pickPart(idx);
            },
            release: () => { releaseLens(); },
            state: () => lensStateObj(),
            onScroll: () => { onLensScroll(); },
          };
        """#
}
