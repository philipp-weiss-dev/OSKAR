import Foundation

/// Gestaltungs- und Zugänglichkeitsregeln, die für jedes Werk gelten, egal was das Modell geschrieben hat.
/// `heal` richtet laufend, was sich ohne Rückfrage richten lässt (Kontrast, winzige Schrift, zu kleine Knöpfe, fehlende Namen,
/// Tastaturbedienung). `audit` meldet, was nur das Modell selbst beheben kann (Überlappungen, Abgeschnittenes, namenlose Knöpfe).
/// Maßstab: WCAG 2.2 AA – Text 4,5:1, große Schrift und Bedienelemente 3:1, alles mit der Tastatur erreichbar.
enum CreationCare {
    /// Steht innerhalb des Baukasten-Skripts und benutzt dessen `esc`, `seen` und `S`.
    static let js = #"""
      const care = (() => {
        const NATIVE = 'button,input:not([type=hidden]),select,textarea,a[href],summary,[contenteditable=true]';
        const ACTIVE = NATIVE + ',[role=button],[role=checkbox],[role=tab],[role=switch],[role=radio],[role=slider],[tabindex]';
        const clicky = new WeakSet(), dragged = new WeakSet(); let keys = false;
        const listen = EventTarget.prototype.addEventListener;
        EventTarget.prototype.addEventListener = function (n, ...r) {
          if (this instanceof Element) { if (n === 'click') clicky.add(this); if (/^(pointerdown|mousedown|touchstart)$/.test(n)) dragged.add(this) }
          if (/^key(down|up)$/.test(n)) keys = true;
          return listen.call(this, n, ...r) };

        // Farben: jede CSS-Schreibweise über ein Pixel nach [r, g, b, a]
        const pen = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true }), known = new Map();
        const rgba = s => { let v = known.get(s); if (v) return v; pen.clearRect(0, 0, 1, 1); pen.fillStyle = '#000'; pen.fillStyle = s; pen.fillRect(0, 0, 1, 1);
          const d = pen.getImageData(0, 0, 1, 1).data; v = [d[0], d[1], d[2], d[3] / 255]; if (known.size > 400) known.clear(); known.set(s, v); return v };
        const over = (f, b) => [0, 1, 2].map(i => f[i] * f[3] + b[i] * (1 - f[3]));
        const lum = c => { const l = [0, 1, 2].map(i => { const v = c[i] / 255; return v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4 }); return .2126 * l[0] + .7152 * l[1] + .0722 * l[2] };
        const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05) };
        // Worauf ein Element steht: der schwarze Grund und alle Flächen darüber; bei Verläufen hellste und dunkelste Stelle
        const grounds = e => { const up = []; for (let x = e; x && x !== document.documentElement; x = x.parentElement) up.unshift(x);
          let at = [[0, 0, 0]];
          for (const x of up) { const c = getComputedStyle(x), flat = rgba(c.backgroundColor); if (flat[3] > .01) at = at.map(b => over(flat, b));
            if (c.backgroundImage.includes('gradient(')) { const stops = (c.backgroundImage.match(/(?:rgba?|color|oklab|oklch|lab|lch|hsla?)\([^()]*\)|#[0-9a-f]{3,8}/gi) || []).map(rgba);
              if (stops.length) { const all = at.flatMap(b => stops.map(s => over(s, b))).sort((p, q) => lum(p) - lum(q)); at = [all[0], all[all.length - 1]] } } }
          return at };
        const worst = (c, at) => Math.min(...at.map(b => ratio(over(c, b), b)));
        const readable = (c, at, need) => { const dark = lum(at[0]) + lum(at[at.length - 1]) < .36, to = dark ? 255 : 0;
          for (let k = .15; k <= 1.01; k += .17) { const m = [0, 1, 2].map(i => Math.round(c[i] + (to - c[i]) * Math.min(1, k))); if (worst([...m, 1], at) >= need) return `rgb(${m.join()})` } return dark ? '#fff' : '#000' };

        const texts = () => { const out = [], w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          while (out.length < 500 && w.nextNode()) { const n = w.currentNode, e = n.parentElement;
            if (!n.data.trim() || !e || /^(script|style|option|title|desc|noscript)$/i.test(e.tagName) || e.closest('.sr,#oskar-toast,:disabled,[aria-disabled=true]')) continue; out.push([n, e]) } return out };
        const size = e => { const f = parseFloat(getComputedStyle(e).fontSize); if (!(e instanceof SVGElement)) return f; const m = e.getScreenCTM && e.getScreenCTM(); return m ? f * Math.hypot(m.a, m.b) : f };
        const need = (e, f) => f >= 24 || (f >= 18.6 && parseInt(getComputedStyle(e).fontWeight) >= 700) ? 3 : 4.5;
        const SIGNS = { '×': 'Entfernen', '✕': 'Entfernen', '✖': 'Entfernen', 'x': 'Entfernen', '+': 'Hinzufügen', '＋': 'Hinzufügen', '−': 'Weniger', '-': 'Weniger', '–': 'Weniger', '✓': 'Erledigt', '←': 'Zurück', '→': 'Weiter', '‹': 'Zurück', '›': 'Weiter', '▶': 'Start', '⏸': 'Pause', '↺': 'Zurücksetzen', '⟲': 'Zurücksetzen', '↻': 'Zurücksetzen' };
        const en = /^en/.test(S.lang || ''), SIGNS_EN = { Entfernen: 'Remove', Hinzufügen: 'Add', Weniger: 'Less', Erledigt: 'Done', Zurück: 'Back', Weiter: 'Next', Start: 'Start', Pause: 'Pause', Zurücksetzen: 'Reset' };
        const words = t => /[\p{L}\p{N}]/u.test(t || '');
        const name = e => { const by = (e.getAttribute('aria-labelledby') || '').split(/\s+/).map(i => i && document.getElementById(i)).filter(Boolean).map(x => x.textContent).join(' ');
          const l = by || e.getAttribute('aria-label') || (e.labels && [...e.labels].map(x => x.textContent).join(' ')) || ''; if (words(l)) return l.trim();
          return /^(INPUT|SELECT|TEXTAREA)$/.test(e.tagName) ? (/^(button|submit|reset)$/.test(e.type) ? e.value : '') || e.title || '' : (e.textContent.trim() || [...e.querySelectorAll('svg title,[aria-label]')].map(x => x.getAttribute('aria-label') || x.textContent).join(' ') || e.title || '') };
        const near = e => { for (let x = e, i = 0; x && i < 3; x = x.parentElement, i++) { const p = x.previousElementSibling; if (p && !p.matches(ACTIVE) && !p.querySelector(ACTIVE) && words(p.textContent) && p.textContent.trim().length < 50) return p.textContent.trim() } return '' };
        const pointer = e => getComputedStyle(e).cursor === 'pointer';

        // Klickbare Flächen, die keine Knöpfe sind. Hört ein Behälter für seine Kinder zu, sind die Kinder gemeint.
        const loose = () => { const out = []; for (const e of document.body.querySelectorAll('*')) { if (out.length > 60) break;
            if (e.closest(ACTIVE + ',label,.oskar-ask') || e.querySelector(ACTIVE)) continue;
            const hand = pointer(e) && !(e.parentElement !== document.body && pointer(e.parentElement)), own = clicky.has(e) || typeof e.onclick === 'function';
            if (!hand && !own) continue; if (!hand && [...e.querySelectorAll('*')].some(pointer)) continue;
            // Ohne Hand-Zeiger und mit vielen Teilen: eher ein Zuhörer für alles darin als ein Knopf
            if (!hand && e.childElementCount > 3) continue;
            if (seen(e)) out.push(e) } return out };

        // Der Wert im Kreis darf den Ring nie berühren: Schrift so weit verkleinern, dass sie hineinpasst
        const fit = () => { const n = document.querySelector('.nest'); if (!n || /^(balken|linie)$/.test(n.dataset.form || '')) return; const b = n.getBoundingClientRect(), room = Math.min(b.width, b.height) * .57; if (room < 40) return;
          for (const e of n.children) { if (e.matches('.oskar-track,.sr') || !e.textContent.trim()) continue; const key = e.textContent + '|' + Math.round(room); if (e.__fit === key) continue;
            if (e.__fit) e.style.fontSize = ''; e.__fit = key; const g = document.createRange(); g.selectNodeContents(e); const w = g.getBoundingClientRect().width, f = parseFloat(getComputedStyle(e).fontSize);
            if (w > room) e.style.fontSize = Math.max(12, Math.floor(f * room / w)) + 'px' } };

        function heal() {
          fit();
          for (const e of loose()) { e.setAttribute('tabindex', '0'); if (!e.hasAttribute('role')) e.setAttribute('role', 'button'); e.dataset.oskarKey = '' }
          for (const e of document.querySelectorAll('[tabindex]')) if (e.tabIndex > 0) e.tabIndex = 0;
          for (const e of document.querySelectorAll(ACTIVE)) { if (e.closest('.oskar-ask')) continue;
            if (!words(name(e)) && (!e.matches('[tabindex]') || e.matches(NATIVE + ',[role]'))) { const sign = SIGNS[e.textContent.trim().toLowerCase()], t = sign ? (en ? SIGNS_EN[sign] : sign) : e.placeholder || (/^(INPUT|SELECT|TEXTAREA)$/.test(e.tagName) ? near(e) : ''); if (t) e.setAttribute('aria-label', t) }
            if (e.matches('button,select,input:not([type=checkbox]):not([type=radio]):not([type=range]),[role=button]') && !(e instanceof SVGElement)) { const r = e.getBoundingClientRect(); if (r.width > 1 && r.height > 1) { if (r.height < 28) e.style.minHeight = '28px'; if (r.width < 28) e.style.minWidth = '28px' } } }
          for (const e of document.querySelectorAll('canvas,svg[role=img]')) if (!e.getAttribute('aria-label') && !e.closest('[aria-label],[aria-hidden]') && !e.querySelector('title')) { const t = near(e); if (t) { e.setAttribute('role', 'img'); e.setAttribute('aria-label', t) } }
          const done = new Set();
          for (const [, e] of texts()) { if (done.has(e)) continue; done.add(e);
            const f = size(e), svg = e instanceof SVGElement; if (!f) continue;
            if (f < 11.9) e.style.fontSize = svg ? parseFloat(getComputedStyle(e).fontSize) * 12 / f + 'px' : '12px';
            const s = getComputedStyle(e), c = rgba(svg ? s.fill : s.color); if (svg && s.fill === 'none' || c[3] < .02) continue;
            const at = grounds(e), n = need(e, f); if (worst(c, at) < n) e.style.setProperty(svg ? 'fill' : 'color', readable(over(c, at[0]), at, n)) }
        }
        addEventListener('keydown', e => { const t = e.target; if (t && t.dataset && 'oskarKey' in t.dataset && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); t.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })) } });

        const tag = e => '<' + e.tagName.toLowerCase() + (e.id ? '#' + e.id : '') + (typeof e.className === 'string' && e.className ? '.' + e.className.trim().split(/\s+/).slice(0, 2).join('.') : '') + '>';
        const cut = t => '„' + t.trim().replace(/\s+/g, ' ').slice(0, 28) + '“';
        const hit = (a, b) => { const w = Math.min(a.right, b.right) - Math.max(a.left, b.left), h = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top); return w > 5 && h > 5 ? w * h / Math.max(1, Math.min(a.width * a.height, b.width * b.height)) : 0 };
        const floats = e => { for (let x = e; x && x !== document.body; x = x.parentElement) if (/fixed|sticky/.test(getComputedStyle(x).position)) return true; return false };
        const veil = e => { let o = 1; for (let x = e; x; x = x.parentElement) o *= parseFloat(getComputedStyle(x).opacity); return o };

        // Was heal nicht richten konnte, in Worten, mit denen das Modell etwas anfangen kann
        function audit() {
          const bad = [], say = m => { if (!bad.includes(m)) bad.push(m) }, wide = document.documentElement.clientWidth;
          const controls = [...document.querySelectorAll(ACTIVE)].filter(e => seen(e) && !e.closest('.oskar-ask')).slice(0, 90);
          for (const e of controls) { if (!words(name(e)) && e.matches(NATIVE + ',[role]')) say('Bedienelement ohne Namen: ' + tag(e) + ' braucht ein <label> oder aria-label.');
            const r = e.getBoundingClientRect(), l = e.labels && e.labels[0] && e.labels[0].getBoundingClientRect(); if (Math.max(r.height, l ? l.height : 0) < 24 || Math.max(r.width, l ? l.width : 0) < 24) say('Zu klein zum Treffen: ' + tag(e) + ' ' + cut(name(e)) + ' (mindestens 44 Punkte, nie unter 24).') }
          for (let i = 0; i < controls.length; i++) for (let k = i + 1; k < controls.length; k++) { const a = controls[i], b = controls[k]; if (a.contains(b) || b.contains(a) || floats(a) !== floats(b)) continue;
            if (hit(a.getBoundingClientRect(), b.getBoundingClientRect()) > .2) say('Bedienelemente überlappen sich: ' + tag(a) + ' ' + cut(name(a)) + ' und ' + tag(b) + ' ' + cut(name(b)) + '.') }
          const runs = []; for (const [n, e] of texts()) { if (!seen(e) || floats(e)) continue; const g = document.createRange(); g.selectNodeContents(n); const r = g.getBoundingClientRect(); if (r.width < 2 || r.height < 2) continue; runs.push([n, e, r]);
            const v = veil(e); if (v > .05 && v < .99 && !e.closest('[aria-hidden=true]')) { const s = getComputedStyle(e), c = rgba(e instanceof SVGElement ? s.fill : s.color); if (worst([c[0], c[1], c[2], c[3] * v], grounds(e)) < need(e, size(e)) - .2) say('Text zu blass durch opacity: ' + cut(n.data) + ' in ' + tag(e) + '. Nimm var(--soft) statt opacity.') }
            let box = e, clip = null; for (let i = 0; box && box !== document.body && i < 5; box = box.parentElement, i++) { const s = getComputedStyle(box); if (/auto|scroll/.test(s.overflowX + s.overflowY) || s.textOverflow === 'ellipsis') break; if (/hidden|clip/.test(s.overflowX + s.overflowY)) { clip = box; break } }
            if (clip) { const b = clip.getBoundingClientRect(); if (r.right > b.right + 3 || r.bottom > b.bottom + 4 || r.left < b.left - 3) say('Text ist abgeschnitten: ' + cut(n.data) + ' in ' + tag(clip) + '.') }
            else if (r.left < -2 || r.right > wide + 3) say('Text ragt seitlich hinaus: ' + cut(n.data) + ' in ' + tag(e) + '.') }
          for (let i = 0; i < Math.min(runs.length, 160); i++) for (let k = i + 1; k < Math.min(runs.length, 160); k++) { const [a, x, p] = runs[i], [b, y, q] = runs[k]; if (p.bottom < q.top || q.bottom < p.top || x.contains(y) || y.contains(x)) continue;
            if (hit(p, q) > .3) say('Texte liegen übereinander: ' + cut(a.data) + ' und ' + cut(b.data) + '.') }
          for (const e of document.querySelectorAll('canvas,svg')) { if (!seen(e) || e.closest('button,[aria-hidden=true]')) continue;
            if (dragged.has(e) && !keys && !controls.length) say(tag(e) + ' lässt sich nur mit dem Zeiger bedienen. Biete dasselbe mit Knöpfen, Reglern oder Pfeiltasten an.');
            if (!e.getAttribute('aria-label') && !e.closest('[aria-label],figure') && !e.querySelector('title') && e.getBoundingClientRect().width > 90) say(tag(e) + ' ist ein Bild ohne Beschreibung: role="img" und aria-label mit der Aussage ergänzen.') }
          const nest = document.querySelectorAll('.nest'); if (nest.length > 1) say('Es darf nur ein .nest geben, OSKARs Schwarm ist nur einmal da.');
          if (nest[0] && !/^(kugel)?$/.test(nest[0].dataset.form || '') && !/\d/.test(nest[0].textContent.replace(/\s/g, '') + (nest[0].getAttribute('aria-label') || ''))) say('Der Wert, den der Schwarm im .nest zeigt, muss dort auch als Text stehen (oder als label bei oskar.form).');
          if (nest[0] && seen(nest[0]) && nest[0].getBoundingClientRect().top + scrollY > innerHeight * .5) say('Das .nest mit OSKARs Schwarm liegt zu tief und ist erst nach Scrollen ganz zu sehen: Setze es an den Anfang, Formulare und Listen daneben oder darunter.');
          const go = document.querySelector('.primary'), ask = document.querySelector('input,select,textarea');
          if (nest[0] && go && seen(go) && !floats(go) && !(ask && ask.compareDocumentPosition(go) & 4) && go.getBoundingClientRect().top + scrollY > innerHeight - 24) say('Die wichtigste Handlung ' + cut(name(go)) + ' ist erst nach Scrollen zu sehen: Rücke sie direkt unter das .nest und kürze, was davor steht.');
          if (document.querySelectorAll('.card').length > 5 && !nest.length) say('Nur gleichförmige Kästen: Gib dem Werk eine Gestalt, die zur Sache passt.');
          return bad.slice(0, 7);
        }
        return { heal, audit, ACTIVE };
      })();
    """#
}
