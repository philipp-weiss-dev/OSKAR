import Foundation

/// Gestaltungs- und Werkzeugkasten, der in jedes Werk eingebaut wird. So sehen alle aus wie ein Teil von OSKAR, das Modell muss
/// weniger schreiben (schneller da), und jedes Werk lässt sich auf dieselbe Weise prüfen.
enum CreationKit {
    /// Was das Modell über den Baukasten wissen muss.
    static let manual = """
    BAUKASTEN (schon eingebaut, nicht noch einmal definieren):
    Aussehen: dunkler, durchsichtiger Hintergrund, helle Schrift, eine Akzentfarbe `var(--accent)`. Setze keinen Hintergrund auf body. \
    Schlichte Elemente (h1, h2, p, button, input, select, textarea, table, ul, input[type=range], input[type=checkbox], progress) sind schon gestaltet.
    Klassen: .card (Fläche, für jeden Abschnitt), .grid (Karten nebeneinander, bricht selbst um), .row (Zeile, bricht um), .grow (füllt die Zeile), \
    .big (große Zahl), .muted (leiser Text), .chip (kleines Etikett), .list und darin .item (Liste mit Zeilen), .empty (freundlicher Leerzustand), .good/.warn/.bad (Farben); \
    button.primary (Hauptaktion, höchstens eine je Karte), button.quiet (unauffällig), button.icon (nur ein Zeichen, braucht aria-label).
    Farben für eigenes SVG/Canvas: var(--accent), var(--c2), var(--c3), var(--c4), var(--text), var(--line).
    JavaScript:
    - oskar.load(vorgabe) → gespeicherter Stand oder die Vorgabe (sofort, kein Promise). oskar.save(stand) nach JEDER Änderung. Der Stand ist ein Objekt.
    - oskar.chart(element, {type:'bar'|'line'|'donut', labels:[…], series:[{name, values:[…]}], unit:'€'}) zeichnet oder aktualisiert ein Diagramm.
    - oskar.money(zahl, 'EUR'), oskar.number(zahl, nachkommastellen), oskar.date(datum) → schön formatiert. oskar.parse(text) → Zahl, versteht Komma und Punkt.
    - oskar.toast(text) kurze Meldung; await oskar.confirm(frage) → true/false; oskar.id() → eindeutige Kennung; oskar.esc(text) → sicher für innerHTML.
    - oskar.swarm('done'|'nod'|'aha') lässt OSKARs Schwarm mitreagieren – sparsam, bei echten Erfolgen (Timer fertig, Ziel erreicht).
    - oskar.test('was geprüft wird', async t => { … }) Selbsttest, läuft nur vor dem Zeigen. t.fill(selektor, wert), t.click(selektor), t.text(selektor), \
    t.count(selektor), t.wait(ms), t.expect(bedingung, 'was falsch ist'). Der Test beginnt evtl. mit schon gespeicherten Daten – vergleiche also vorher/nachher.
    Gibt es nicht: Internet, fremde Bibliotheken, Bilder aus dem Netz, localStorage, Cookies, alert/confirm/prompt, Links nach außen, Worker, neue Fenster.
    """

    static let css = """
    :root{--accent:#59a6ff;--c2:#7de0c6;--c3:#f5b971;--c4:#c79bff;--text:rgba(255,255,255,.93);--soft:rgba(255,255,255,.62);--line:rgba(255,255,255,.13);--fill:rgba(255,255,255,.065);color-scheme:dark}
    *{box-sizing:border-box}html,body{margin:0;background:transparent;height:auto}
    body{font:15px/1.45 -apple-system,system-ui,sans-serif;color:var(--text);padding:4px 18px 22px;-webkit-user-select:none;user-select:none;overflow-wrap:break-word}
    input,textarea,.select{-webkit-user-select:text;user-select:text}
    h1{font:650 24px/1.2 ui-rounded,-apple-system,sans-serif;margin:6px 0 14px}h2{font:600 16px/1.3 ui-rounded,-apple-system,sans-serif;margin:0 0 10px}h3{font-size:14px;margin:0 0 6px}
    p{margin:0 0 10px}.card{background:var(--fill);border:1px solid var(--line);border-radius:18px;padding:16px;margin:0 0 14px;min-width:0}
    .card>:last-child,.item>:last-child{margin-bottom:0}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(230px,100%),1fr));gap:14px;margin-bottom:14px}.grid>.card{margin:0}
    .row{display:flex;flex-wrap:wrap;gap:10px;align-items:center;margin-bottom:10px}.row>*{min-width:0}.grow{flex:1 1 140px}
    .big{font:650 38px/1.1 ui-rounded,-apple-system,sans-serif;font-variant-numeric:tabular-nums}.muted,small{color:var(--soft)}small{font-size:12.5px}
    .chip{display:inline-block;padding:3px 10px;border-radius:99px;background:color-mix(in srgb,var(--accent) 20%,transparent);font-size:12.5px}
    .good{color:#7fe0a8}.warn{color:#f7c873}.bad{color:#ff9189}
    button,input,select,textarea{font:inherit;color:inherit;border-radius:12px;border:1px solid var(--line);background:rgba(255,255,255,.08);padding:9px 13px;min-height:40px;max-width:100%}
    button{cursor:default;font-weight:560;transition:transform .12s,background .2s}button:hover{background:rgba(255,255,255,.14)}button:active{transform:scale(.97)}
    button:disabled{opacity:.4}button.primary{background:var(--accent);border-color:transparent;color:#04101f}button.primary:hover{filter:brightness(1.1)}
    button.quiet{background:transparent;border-color:transparent;color:var(--soft)}button.icon{width:40px;padding:0;flex:none}
    :focus-visible{outline:2px solid var(--accent);outline-offset:2px}input:not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color]),select,textarea{width:100%}
    .row>input:not([type=checkbox]):not([type=radio]),.row>select{width:auto;flex:1 1 120px}input::placeholder,textarea::placeholder{color:rgba(255,255,255,.42)}
    label{display:block;color:var(--soft);font-size:13px;margin-bottom:8px}label>input,label>select,label>textarea{margin-top:4px;font-size:15px;color:var(--text)}
    select{appearance:none;-webkit-appearance:none;padding-right:30px;background-image:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='12' height='8' fill='none' stroke='white' stroke-width='2'%3E%3Cpath d='m1 1 5 5 5-5'/%3E%3C/svg%3E");background-repeat:no-repeat;background-position:right 12px center}
    input[type=checkbox],input[type=radio]{width:20px;height:20px;min-height:0;accent-color:var(--accent);flex:none;vertical-align:middle;margin:0 8px 0 0}
    input[type=range]{width:100%;accent-color:var(--accent);padding:0;border:0;background:transparent;min-height:28px}input[type=color]{width:48px;padding:4px}
    progress{width:100%;height:8px;appearance:none;-webkit-appearance:none}progress::-webkit-progress-bar{background:var(--line);border-radius:9px}progress::-webkit-progress-value{background:var(--accent);border-radius:9px;transition:width .4s}
    table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}th{font-weight:560;color:var(--soft);font-size:13px;text-align:left}th,td{padding:8px 6px;border-bottom:1px solid var(--line)}tr:last-child td{border-bottom:0}
    ul,ol{padding-left:20px;margin:0 0 10px}.list{display:flex;flex-direction:column;list-style:none;padding:0;margin:0 0 10px}
    .item{display:flex;align-items:center;gap:10px;padding:9px 0;border-bottom:1px solid var(--line);min-width:0}.item:last-child{border-bottom:0}.item>.grow{overflow:hidden;text-overflow:ellipsis}
    .empty{text-align:center;color:var(--soft);padding:22px 10px}svg,canvas,img{max-width:100%}svg text{font-family:-apple-system,sans-serif}
    #oskar-toast{position:fixed;left:50%;bottom:16px;transform:translate(-50%,12px);opacity:0;transition:.3s;background:rgba(28,38,58,.96);border:1px solid var(--line);border-radius:99px;padding:9px 18px;pointer-events:none;z-index:90;max-width:90%}
    #oskar-toast.on{opacity:1;transform:translate(-50%,0)}
    .oskar-ask{position:fixed;inset:0;display:grid;place-items:center;background:rgba(0,0,0,.55);z-index:95;padding:20px}.oskar-ask>div{background:rgb(24,31,46);border:1px solid var(--line);border-radius:20px;padding:20px;max-width:360px}
    ::-webkit-scrollbar{width:8px;height:8px}::-webkit-scrollbar-thumb{background:var(--line);border-radius:9px}
    @media (prefers-reduced-motion:reduce){*{transition:none!important;animation:none!important}}
    """

    /// Läuft vor dem Code des Werks. `window.__start` (Stand, Prüfmodus, Sprache) setzt die App davor.
    static let js = #"""
    (() => {
      const S = window.__start || {}, port = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.oskar;
      const say = m => { try { port && port.postMessage(m) } catch (e) {} };
      const errors = [], tests = [], lang = S.lang || 'de-DE';
      const note = m => { m = String(m).slice(0, 400); if (errors.length < 12 && !errors.includes(m)) { errors.push(m); if (!S.test) say({ kind: 'error', text: m }) } };
      addEventListener('error', e => note(e.message ? e.message + (e.lineno ? ' (Zeile ' + e.lineno + ')' : '') : 'Etwas ließ sich nicht laden'), true);
      addEventListener('unhandledrejection', e => note('Unbehandelt: ' + (e.reason && e.reason.message || e.reason)));
      addEventListener('securitypolicyviolation', e => note('Gesperrt: ' + e.violatedDirective + ' ' + e.blockedURI));
      const log = console.error; console.error = (...a) => { note(a.map(x => x && x.message || String(x)).join(' ')); log.apply(console, a) };
      window.alert = t => oskar.toast(t);
      window.confirm = () => { throw new Error('confirm() gibt es hier nicht – nimm await oskar.confirm(frage)') };
      window.prompt = () => { throw new Error('prompt() gibt es hier nicht – nimm ein Eingabefeld') };
      const wait = ms => new Promise(r => setTimeout(r, ms));
      const clone = v => JSON.parse(JSON.stringify(v));
      let toastTimer, last = 0;
      const NS = 'http://www.w3.org/2000/svg', colors = ['var(--accent)', 'var(--c2)', 'var(--c3)', 'var(--c4)', '#ff9189', '#9fb4ff'];
      const esc = t => String(t == null ? '' : t).replace(/[&<>"']/g, c => '&#' + c.charCodeAt(0) + ';');
      const num = (v, d) => { v = Number(v); if (!isFinite(v)) v = 0; return new Intl.NumberFormat(lang, d == null ? { maximumFractionDigits: 2 } : { minimumFractionDigits: d, maximumFractionDigits: d }).format(v) };
      function chart(el, o) {
        el = typeof el === 'string' ? document.querySelector(el) : el; if (!el) throw new Error('oskar.chart: Element fehlt');
        const labels = o.labels || [], unit = o.unit ? ' ' + o.unit : '';
        const series = (o.series || [{ name: '', values: o.values || [] }]).map(s => ({ name: s.name || '', values: (s.values || []).map(v => isFinite(+v) ? +v : 0) }));
        const val = v => num(v, v % 1 && /^[€$£]$/.test(o.unit || '') ? 2 : undefined) + unit;
        const all = series.flatMap(s => s.values), W = 600, H = 260, legend = [];
        if (!all.length || (o.type === 'donut' && !all.some(v => v > 0))) { el.innerHTML = '<div class="empty">Noch keine Daten</div>'; return }
        let g = '';
        if (o.type === 'donut') {
          const v = series[0].values.map(x => Math.max(0, x)), sum = v.reduce((a, b) => a + b, 0), R = 92, C = 2 * Math.PI * R; let at = 0;
          v.forEach((x, i) => { const p = x / sum; if (!p) return; g += `<circle cx="130" cy="130" r="${R}" fill="none" stroke="${colors[i % 6]}" stroke-width="30" stroke-dasharray="${Math.max(.5, p * C - 3)} ${C}" stroke-dashoffset="${-at * C}" transform="rotate(-90 130 130)"><title>${esc(labels[i])}: ${esc(val(x))}</title></circle>`; at += p;
            legend.push([labels[i], val(x), i]) });
          g += `<text x="130" y="139" text-anchor="middle" fill="var(--text)" font-size="25" font-weight="600">${num(sum, sum % 1 ? 2 : 0)}</text>`;
          el.innerHTML = `<div class="row"><svg viewBox="0 0 260 260" style="width:210px;flex:0 1 210px" role="img">${g}</svg><div style="flex:1 1 170px">${legend.map(l => `<div class="item"><span style="width:11px;height:11px;border-radius:9px;background:${colors[l[2] % 6]};flex:none"></span><span class="grow">${esc(l[0])}</span><b style="white-space:nowrap">${esc(l[1])}</b></div>`).join('')}</div></div>`; return
        }
        let hi = Math.max(0, ...all), lo = Math.min(0, ...all); if (hi === lo) hi = lo + 1;
        const step = (() => { const r = (hi - lo) / 4, p = 10 ** Math.floor(Math.log10(r)), m = r / p; return (m <= 1 ? 1 : m <= 2 ? 2 : m <= 5 ? 5 : 10) * p })();
        hi = Math.ceil(hi / step) * step; lo = Math.floor(lo / step) * step;
        const L = 58, T = 12, B = 30, n = Math.max(labels.length, ...series.map(s => s.values.length)), y = v => T + (H - T - B) * (1 - (v - lo) / (hi - lo));
        for (let v = lo; v <= hi + step / 2; v += step) g += `<line x1="${L}" x2="${W}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${L - 8}" y="${y(v) + 4}" text-anchor="end" fill="var(--soft)" font-size="12">${new Intl.NumberFormat(lang, { notation: Math.abs(hi) >= 10000 ? 'compact' : 'standard', maximumFractionDigits: 2 }).format(v)}</text>`;
        const slot = (W - L) / n, every = Math.ceil(n / 10);
        for (let i = 0; i < n; i++) if (i % every === 0) g += `<text x="${o.type === 'line' && n > 1 ? L + 8 + i * (W - L - 20) / (n - 1) : L + slot * (i + .5)}" y="${H - 9}" text-anchor="${o.type === 'line' && n > 1 && i === n - 1 ? 'end' : o.type === 'line' && i === 0 ? 'start' : 'middle'}" fill="var(--soft)" font-size="12">${esc(String(labels[i] == null ? '' : labels[i]).slice(0, 12))}</text>`;
        series.forEach((s, k) => { const c = colors[k % 6];
          if (o.type === 'line') { const p = s.values.map((v, i) => [n > 1 ? L + 8 + i * (W - L - 20) / (n - 1) : L + slot / 2, y(v)]);
            g += `<polyline points="${p.map(q => q.join()).join(' ')}" fill="none" stroke="${c}" stroke-width="3" stroke-linejoin="round" stroke-linecap="round"/>`; if (n <= 40) p.forEach((q, i) => { g += `<circle cx="${q[0]}" cy="${q[1]}" r="4" fill="${c}"><title>${esc(labels[i])}: ${esc(val(s.values[i]))}</title></circle>` })
          } else { const w = Math.min(54, slot * .7 / series.length);
            s.values.forEach((v, i) => { const x = L + slot * (i + .5) - w * series.length / 2 + k * w, a = y(Math.max(0, v)), h = Math.max(1, Math.abs(y(v) - y(0))); g += `<rect x="${x + 1}" y="${a}" width="${Math.max(1, w - 2)}" height="${h}" rx="${Math.min(6, w / 4)}" fill="${c}"><title>${esc(labels[i])}: ${esc(val(v))}</title></rect>` }) } });
        el.innerHTML = `<svg viewBox="0 0 ${W} ${H}" style="width:100%;display:block" role="img">${g}</svg>` + (series.length > 1 ? `<div class="row" style="margin:6px 0 0">${series.map((s, k) => `<small><span style="color:${colors[k % 6]}">●</span> ${esc(s.name)}</small>`).join('')}</div>` : '');
      }
      const oskar = {
        load: d => { d = d === undefined ? {} : d; const s = S.data; return s && typeof s === 'object' ? (Array.isArray(s) || Array.isArray(d) ? clone(s) : Object.assign(clone(d), clone(s))) : clone(d) },
        save: v => { const t = JSON.stringify(v); if (t === undefined) return; if (t.length > 2e6) return note('Zu viele Daten zum Speichern'); S.data = JSON.parse(t); if (!S.test) say({ kind: 'save', data: t }) },
        chart, esc, number: num, id: () => Math.random().toString(36).slice(2, 10),
        money: (v, c) => new Intl.NumberFormat(lang, { style: 'currency', currency: c || 'EUR' }).format(isFinite(+v) ? +v : 0),
        date: (d, o) => { d = new Date(d); return isNaN(d) ? '–' : new Intl.DateTimeFormat(lang, o || { weekday: 'short', day: 'numeric', month: 'short' }).format(d) },
        parse: t => { t = String(t == null ? '' : t).replace(/[^\d,.\-]/g, ''); const c = t.lastIndexOf(','), p = t.lastIndexOf('.');
          if (c > -1 && p > -1) t = c > p ? t.replace(/\./g, '').replace(',', '.') : t.replace(/,/g, ''); else if (c > -1) t = t.replace(',', '.'); const n = parseFloat(t); return isFinite(n) ? n : 0 },
        toast: t => { let e = document.getElementById('oskar-toast'); if (!e) { e = document.createElement('div'); e.id = 'oskar-toast'; e.setAttribute('role', 'status'); document.body.append(e) } e.textContent = t; e.classList.add('on'); clearTimeout(toastTimer); toastTimer = setTimeout(() => e.classList.remove('on'), 2600) },
        confirm: q => S.test ? Promise.resolve(true) : new Promise(done => { const o = document.createElement('div'); o.className = 'oskar-ask'; o.innerHTML = `<div role="alertdialog" aria-modal="true"><p>${esc(q)}</p><div class="row" style="justify-content:flex-end;margin:0"><button class="quiet">Abbrechen</button><button class="primary">Ja</button></div></div>`;
          const end = v => { o.remove(); removeEventListener('keydown', key, true); done(v) }, key = e => { if (e.key === 'Escape') { e.stopPropagation(); end(false) } }; addEventListener('keydown', key, true);
          const [no, yes] = o.querySelectorAll('button'); no.onclick = () => end(false); yes.onclick = () => end(true); document.body.append(o); yes.focus() }),
        swarm: g => { const n = Date.now(); if (S.test || n - last < 1500) return; last = n; say({ kind: 'swarm', gesture: String(g) }) },
        test: (name, f) => { if (S.test) tests.push([String(name), f]) }
      };
      Object.defineProperty(window, 'oskar', { value: Object.freeze(oskar), writable: false });
      const find = s => { const e = typeof s === 'string' ? document.querySelector(s) : s; if (!e) throw new Error('Element fehlt: ' + s); return e };
      const seen = e => { const r = e.getBoundingClientRect(), c = getComputedStyle(e); return r.width > 1 && r.height > 1 && c.visibility !== 'hidden' && c.opacity !== '0' };
      const t = {
        fill: async (s, v) => { const e = find(s); e.focus && e.focus(); if (e.type === 'checkbox' || e.type === 'radio') { if (e.checked !== !!v) e.click() } else { e.value = v; e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true })) } await wait(20) },
        click: async s => { const e = find(s); if (e.disabled) throw new Error('Knopf ist gesperrt: ' + s); e.click(); await wait(60) },
        text: s => find(s).textContent.trim().replace(/\s+/g, ' '), count: s => document.querySelectorAll(s).length, wait: ms => wait(Math.min(ms || 0, 1500)),
        expect: (ok, m) => { if (!ok) throw new Error(m || 'Erwartung nicht erfüllt') }
      };
      const wide = () => document.documentElement.scrollWidth - document.documentElement.clientWidth;
      // Bedienung durch OSKAR: jedes Bedienelement hat eine Nummer, die es behält, solange es da ist
      const ids = new WeakMap(); let nextId = 1;
      const short = (x, n) => String(x || '').trim().replace(/\s+/g, ' ').slice(0, n);
      const usable = () => [...document.querySelectorAll('input,select,textarea,button,[contenteditable=true],[role=button],[role=checkbox],[role=tab]')]
        .filter(e => (e.type !== 'hidden' && e.type !== 'file') && seen(e) && !e.closest('.oskar-ask'));
      const label = e => { const l = e.getAttribute('aria-label') || (e.labels && [...e.labels].map(x => { const c = x.cloneNode(true); c.querySelectorAll('input,select,textarea,button').forEach(y => y.remove()); return c.textContent }).join(' ').trim())
          || (/^(INPUT|SELECT|TEXTAREA)$/.test(e.tagName) ? e.placeholder || e.title || e.name || e.id : e.textContent.trim() || e.title);
        const row = e.closest('.item,li,tr'); return short(l, 70) + (row && !/^(INPUT|SELECT|TEXTAREA)$/.test(e.tagName) ? ' (bei: ' + short(row.textContent, 60) + ')' : '') };
      const kind = e => e.tagName === 'SELECT' ? 'Auswahl' : e.tagName === 'BUTTON' || e.type === 'button' || e.type === 'submit' || e.getAttribute('role') === 'button' || e.getAttribute('role') === 'tab' ? 'Knopf'
        : e.type === 'checkbox' || e.type === 'radio' ? 'Häkchen' : e.type === 'number' ? 'Zahlenfeld' : e.type === 'range' ? 'Regler ' + (e.min || 0) + ' bis ' + (e.max || 100) : e.type === 'date' ? 'Datum (JJJJ-MM-TT)' : e.type === 'time' ? 'Uhrzeit (HH:MM)' : 'Textfeld';
      const describe = () => { const t = document.getElementById('oskar-toast'), was = t && t.style.display; if (t) t.style.display = 'none';
        const text = document.body.innerText.trim().replace(/\n\s*\n+/g, '\n').slice(0, 2000); if (t) t.style.display = was;
        const ask = document.querySelector('.oskar-ask p');
        return { text, toast: t && t.classList.contains('on') ? t.textContent : '', ask: ask ? ask.textContent : '',
          controls: usable().slice(0, 50).map(e => { if (!ids.has(e)) ids.set(e, nextId++); const k = kind(e);
            const v = k === 'Knopf' ? '' : k === 'Häkchen' ? (e.checked ? ' = an' : ' = aus') : k === 'Auswahl' ? ' = ' + short(e.selectedOptions[0] && e.selectedOptions[0].text, 40) + ' [' + [...e.options].slice(0, 12).map(o => short(o.text, 30)).join(' | ') + ']' : ' = „' + short(e.value === undefined ? e.textContent : e.value, 60) + '“';
            return ids.get(e) + ': ' + k + ' „' + label(e) + '“' + v + (e.disabled ? ' (gesperrt)' : '') }) } };
      const setter = (e, v) => { const p = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement : HTMLInputElement; Object.getOwnPropertyDescriptor(p.prototype, 'value').set.call(e, v) };
      const use = async steps => { let done = 0, error = '';
        for (const s of steps) { try {
          const e = usable().find(x => ids.get(x) === Number(s.nr)); if (!e) throw new Error('Nummer ' + s.nr + ' gibt es hier nicht');
          if (e.disabled) throw new Error('„' + label(e) + '“ ist gesperrt');
          const k = kind(e), has = s.value !== undefined && s.value !== null;
          if (k === 'Knopf') e.click();
          else if (!has) throw new Error('Für „' + label(e) + '“ fehlt value');
          else { let v = String(s.value).trim(); e.focus && e.focus();
            if (k === 'Häkchen') { const on = !/^(false|aus|nein|no|off|0)$/i.test(v); if (e.checked !== on) e.click() }
            else {
              if (k === 'Auswahl') { const o = [...e.options].find(o => o.value === v || o.text.trim().toLowerCase() === v.toLowerCase()); if (!o) throw new Error('„' + v + '“ steht nicht zur Auswahl'); e.value = o.value }
              else if (e.isContentEditable) e.textContent = v;
              else { if (e.type === 'number' || e.type === 'range') v = String(oskar.parse(v)); setter(e, v); if (v && !e.value) throw new Error('„' + label(e) + '“ nimmt „' + v + '“ nicht an') }
              e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true })) } }
          done++; await wait(60); if (document.querySelector('.oskar-ask')) break;
        } catch (x) { error = String(x && x.message || x); break } }
        await wait(150); return { done, error, ...describe() } };
      Object.defineProperty(window, '__oskar', { value: Object.freeze({
        describe, use,
        rects: () => { const W = innerWidth || 1, H = innerHeight || 1, out = [];
          for (const e of document.querySelectorAll('.card,h1,.big,button,input,select,textarea,canvas,svg,table')) { if (out.length > 17) break; if (e.closest('svg') !== null && e.tagName !== 'svg') continue;
            const r = e.getBoundingClientRect(); if (!seen(e) || r.top > H - 6 || r.bottom < 4 || r.width < 14) continue; out.push([r.left / W, Math.max(0, r.top) / H, r.width / W, (Math.min(H, r.bottom) - Math.max(0, r.top)) / H]) } return out },
        check: async () => { await wait(180); const bad = [];
          const text = document.body.innerText.trim(); if (text.length < 2 && !document.querySelector('canvas,svg')) bad.push('Die Seite ist leer.');
          if (wide() > 4) bad.push('Der Inhalt ist ' + wide() + ' Punkte breiter als die Ansicht (seitliches Scrollen).');
          for (const [name, f] of tests.slice(0, 8)) { try { await Promise.race([f(t), wait(5000).then(() => { throw new Error('dauert zu lange') })]) } catch (e) { bad.push('Test „' + name + '“: ' + (e && e.message || e)) } }
          if (!tests.length) for (const b of [...document.querySelectorAll('button')].slice(0, 15)) if (b.isConnected && !b.disabled && seen(b)) { b.click(); await wait(40) }
          await wait(120); if (wide() > 4 && !bad.some(b => b.includes('breiter'))) bad.push('Nach der Bedienung ist der Inhalt ' + wide() + ' Punkte zu breit.');
          return { problems: [...errors, ...bad].slice(0, 8), tests: tests.length, alive: text.length > 1 || !!document.querySelector('canvas,svg') } }
      }), writable: false });
    })();
    """#

    /// Vollständige Seite aus dem Code des Werks.
    @MainActor
    static func page(_ code: String, data: String?, test: Bool, accent: String, language: String) -> String {
        // Der Stand steht als Text im Skript: „<“ und Zeilentrenner entschärfen, damit er dort nie etwas beenden kann
        let safe = (data ?? "null").replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        let head = "<style>\(css)\n:root{--accent:\(accent)}</style>"
            + "<script>window.__start={test:\(test),lang:\"\(language.filter { $0.isLetter || $0 == "-" })\",data:\(safe)};</script><script>\(js)</script>"
        return CreationLock.sealed(head: head, body: code)
    }
}
