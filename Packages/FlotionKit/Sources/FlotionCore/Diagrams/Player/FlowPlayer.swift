extension DiagramTemplate {
    /// Registry of optional tool scripts. Each document includes only the tool its scene uses.
    static let flowTools: [String: String] = [
        "rows": flowToolRows,
        "grips": flowToolGrips,
        "ruler": flowToolRuler,
        "sum": flowToolSum,
        "compare": flowToolCompare,
        "quarters": flowToolQuarters,
        "zoom": flowToolZoom,
        "moment": flowToolMoment,
        "fold": flowToolFold,
        "share": flowToolShare,
        "regions": flowToolRegions,
    ]

    /// Draws a persistent scene and animates its changes as the player moves between steps.
    static func flowPlayer(for scene: FlowScene) -> String {
        var parts = [flowPlayerSetup, flowPlayerMarks, flowPlayerSteps]
        if let tool = scene.lens?.tool, let script = flowTools[tool.name], !script.isEmpty {
            parts.append(script)
        }
        parts.append(flowPlayerLens)
        parts.append(flowPlayerWalk)
        parts.append(flowPlayerEnd)
        return parts.joined(separator: "\n\n")
    }

    static let flowPlayerSetup = #"""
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
          const foot = $('foot'), ans = $('ans'), ansLead = $('ans-lead'), ansBody = $('ans-body');
          const stepAns = $('step-ans'), stepAnsLead = $('step-ans-lead'), stepAnsBody = $('step-ans-body');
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
            autoplay: 2300, afterJourney: 1000, letGo: 80,
          };
          stage.setAttribute('viewBox', [S.x, S.y, S.w, S.h].join(' '));
          stage.style.maxWidth = S.w + 'px';
          if (!S.stepped) fig.classList.add('static');
          const layer = cls => stage.appendChild(el('g', cls ? { class: cls } : {}));
          // A live arrow is drawn again in its own layer, so it paints over resting arrows it crosses.
          const gBack = layer(), gGroups = layer(), gEdges = layer(), gLift = layer(), gLens = layer('lens-layer'), gLabels = layer(), gNodes = layer(), gFront = layer(), gHits = layer('lens-hits'), gTokens = layer();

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
        """#

    static let flowPlayerSteps = #"""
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

          function setTone(e, tone) { if (tone) e.dataset.tone = tone; else delete e.dataset.tone; }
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
            setTone(n.e, state.tone);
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
                setTone(rg, t);
              });
            }
            n.e.classList.toggle('active', state.active);
            if (animate && highlight && changed && state.on && !state.dim) pulse(n.ring, M.changeOpacity);
          }

          function go(i, animate) {
            if (typeof releaseLens === 'function' && lensState.kind !== 'playing') releaseLens();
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
              setTone(e.e, s.tone);
              setTone(e.label, s.tone);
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
            if (typeof syncLensHits === 'function') syncLensHits();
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
            if (typeof leavePlaying === 'function') leavePlaying();
          }
          function seek(i) {
            stop();
            const target = Math.max(0, Math.min(S.steps.length - 1, i));
            if (target !== index) go(target, true);
          }
          function start() {
            if (typeof enterPlaying === 'function') enterPlaying();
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
            if (e.target.closest?.('[data-k]')?.matches?.(':focus-visible')) return;
            if (e.key === 'ArrowRight') { seek(index + 1); e.preventDefault(); }
            if (e.key === 'ArrowLeft') { seek(index - 1); e.preventDefault(); }
            if (e.key === ' ' && !e.target.closest?.('button')) { timer ? stop() : start(); e.preventDefault(); }
          });
        """#

    static let flowPlayerEnd = #"""
          window.flotion = Object.assign({ count: S.steps.length, go: seek, index: () => index }, lensApi);
          icon(false);
          stage.classList.add('no-anim');
          go(0, false);
          stage.getBoundingClientRect();
          stage.classList.remove('no-anim');
        })();
        """#
}
