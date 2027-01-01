import Foundation

/// Gestaltungs- und Werkzeugkasten, der in jedes Werk eingebaut wird. So sehen alle aus wie ein Teil von OSKAR, das Modell muss
/// weniger schreiben (schneller da), und jedes Werk lässt sich auf dieselbe Weise prüfen.
enum CreationKit {
    /// Was das Modell über den Baukasten wissen muss.
    static let manual = """
    DER SCHWARM IST TEIL DES WERKS
    OSKARs Schwarm aus leuchtenden Punkten schwebt nicht daneben, er wohnt im Werk: `<div class="nest" data-form="ring" data-value="0.6">…</div>` ist sein Platz. \
    Dort nimmt er die Form an, die du nennst, und trägt den wichtigsten Wert des Werks. Genau ein .nest je Werk, ohne Scrollen sichtbar, auch schmal: Vor ihm steht höchstens eine Zeile, Formulare und Listen kommen daneben oder darunter. Das Ergebnis steht also vor den Eingaben.
    Formen: kugel (er selbst; mit value 0…1 wird er kleiner oder größer, etwa zum Atmen oder als Menge), ring (Anteil: Zeit, Fortschritt, Budget), \
    welle (Füllstand: Wasser, Vorrat, Energie), balken (2 bis 12 Werte vergleichen, Negatives wächst nach unten), linie (Verlauf, 2 bis 40 Werte).
    - oskar.form({form, value, values:[…], labels:[…], label:'Aussage als Satz'}) ändert die Form jederzeit, auch laufend (Regler, Uhr). values in echten Einheiten, der Baukasten skaliert. \
    Er zeichnet dazu eine feine Linie, die auch ohne Schwarm lesbar ist. Zeichne denselben Wert nicht noch einmal selbst.
    - Der Inhalt von .nest steht mitten im Schwarm (bei balken und linie darüber): der Wert als .big und höchstens eine kurze Zeile dazu, keine Bedienelemente. Der Wert muss dort als Text stehen.
    - Größe über CSS: `.nest{--nest:300px}` (180 bis 420px). Tippt jemand etwas an, fliegen von selbst Funken zum Schwarm.
    - oskar.swarm('done'|'nod'|'aha') lässt ihn reagieren, sparsam, bei echten Erfolgen (Timer fertig, Ziel erreicht).

    BAUKASTEN (schon eingebaut, nicht noch einmal definieren)
    Der Grund ist tiefes Schwarz ohne Rahmen: Das Werk schwebt frei im Raum des Schwarms. Setze keinen Hintergrund auf body und keinen Kasten um das Ganze. Der Name des Werks steht schon darüber, wiederhole ihn nicht.
    Das Werk bekommt die ganze freie Fläche, auch im Vollbild, und ändert seine Größe im Betrieb: Baue mit Anteilen, minmax(0,1fr) und Umbruch, nie mit festen Höhen, 100vh oder overflow:hidden um Inhalte. \
    Das Wichtigste passt ohne Scrollen in 600 Punkte Höhe. Der Wert im .nest bleibt kurz (höchstens etwa acht Zeichen).
    Aufbauten (einer trägt das Werk, frei abwandelbar): .kern (alles sammelt sich um das .nest in der Mitte), .werkbank (zwei Spalten: einstellen und sehen, was passiert), \
    .waage (zwei Seiten, dazwischen das .nest), .strom (Abfolge entlang einer Lichtlinie; .jetzt hebt den aktuellen Schritt hervor), \
    .sterne mit .stern (freie Ansammlung, `style="--g:0…1"` = Größe), .buehne (große Zeichenfläche, Regler darunter), .leiste (Bedienleiste, die unten stehen bleibt).
    Teile: .row (Zeile, bricht um), .grid (Spalten, brechen um), .grow, .list mit .item, .big (große Zahl), .muted, .chip, .empty (Leerzustand), .good/.warn/.bad, .sr (nur für Vorleser), \
    .card (ruhige Fläche; nur, wenn etwas wirklich zusammengefasst werden muss), .wahl mit Knöpfen darin und aria-pressed (Umschalter), \
    button.primary (Hauptaktion, höchstens eine sichtbar), button.quiet, button.icon (nur ein Zeichen, braucht aria-label). Schlichtes HTML (h2, p, button, input, select, textarea, table, range, checkbox, progress) ist gestaltet.
    Maße und Farben: Abstände var(--s1) 4 · var(--s2) 8 · var(--s3) 12 · var(--s4) 20 · var(--s5) 32 · var(--s6) 52 Punkte; var(--accent), var(--c2), var(--c3), var(--c4), var(--text), var(--soft), var(--line), var(--edge) (Ränder von Eingaben). \
    Schriftcharakter der Überschriften und großen Zahlen über `:root{--display:…}`: ui-rounded (Standard), ui-serif, ui-monospace oder -apple-system.
    JavaScript:
    - oskar.load(vorgabe) → gespeicherter Stand oder die Vorgabe (sofort, kein Promise). oskar.save(stand) nach JEDER Änderung. Der Stand ist ein Objekt.
    - oskar.chart(element, {type:'bar'|'line'|'donut', labels:[…], series:[{name, values:[…]}], unit:'€', label:'Aussage'}) zeichnet ein weiteres Diagramm samt Tabelle für Vorleser.
    - oskar.money(zahl, 'EUR'), oskar.number(zahl, nachkommastellen), oskar.date(datum) → schön formatiert. oskar.parse(text) → Zahl, versteht Komma und Punkt.
    - oskar.toast(text) kurze Meldung (wird auch vorgelesen); await oskar.confirm(frage) → true/false; oskar.id() → eindeutige Kennung; oskar.esc(text) → sicher für innerHTML.
    - oskar.calm → true, wenn der Nutzer weniger Bewegung möchte: dann eigene Animationen per JavaScript weglassen (CSS-Bewegung schaltet der Baukasten ab).
    - oskar.test('was geprüft wird', async t => { … }) Selbsttest, läuft nur vor dem Zeigen. t.fill(selektor, wert), t.click(selektor), t.text(selektor), \
    t.count(selektor), t.wait(ms), t.expect(bedingung, 'was falsch ist'). Vor fill, click und wait steht immer await. t.wait spult Uhr und Timer vor, auch Minuten sind sofort um. Der Test beginnt evtl. mit schon gespeicherten Daten – vergleiche also vorher/nachher.
    Gibt es nicht: Internet, fremde Bibliotheken, Bilder aus dem Netz, localStorage, Cookies, alert/confirm/prompt, Links nach außen, Worker, neue Fenster.
    """

    static let css = """
    :root{--accent:#59a6ff;--c2:#7de0c6;--c3:#f5b971;--c4:#c79bff;--text:rgba(255,255,255,.94);--soft:rgba(255,255,255,.68);--line:rgba(255,255,255,.16);--edge:rgba(255,255,255,.46);--fill:rgba(255,255,255,.065);
    --s1:4px;--s2:8px;--s3:12px;--s4:20px;--s5:32px;--s6:52px;--display:ui-rounded,-apple-system,sans-serif;--ease:cubic-bezier(.2,.8,.2,1);--nest:320px;--page:1080px;color-scheme:dark}
    @media (prefers-contrast:more){:root{--text:#fff;--soft:rgba(255,255,255,.86);--line:rgba(255,255,255,.4);--edge:rgba(255,255,255,.8);--fill:rgba(255,255,255,.12)}}
    *{box-sizing:border-box}html,body{margin:0;background:transparent;height:auto}
    /* Senkrecht mittig über das Raster der Wurzel. Nicht align-content am body: Dort malt WebKit nach unten gerückte Teile nur bis zu ihrer alten Unterkante */
    html{display:grid;grid-template-columns:minmax(0,1fr);align-content:safe center;min-height:100vh}
    body{font:16px/1.5 -apple-system,system-ui,sans-serif;color:var(--text);padding:18px 20px 34px;width:100%;max-width:var(--page);margin:0 auto;-webkit-user-select:none;user-select:none;overflow-wrap:break-word;-webkit-font-smoothing:antialiased}
    input,textarea,.select{-webkit-user-select:text;user-select:text}
    h1{font:650 26px/1.2 var(--display);margin:0 0 var(--s4);text-wrap:balance}h2{font:600 18px/1.3 var(--display);margin:0 0 var(--s3);text-wrap:balance}h3{font-size:15px;margin:0 0 var(--s2)}
    p{margin:0 0 var(--s3);max-width:68ch;text-wrap:pretty}
    .card{background:linear-gradient(180deg,rgba(255,255,255,.085),rgba(255,255,255,.03));border-radius:22px;padding:var(--s4);margin:0 0 var(--s4);min-width:0}
    .card>:last-child,.item>:last-child{margin-bottom:0}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(230px,100%),1fr));gap:var(--s4);margin-bottom:var(--s4)}.grid>.card{margin:0}
    .row{display:flex;flex-wrap:wrap;gap:var(--s3);align-items:center;margin-bottom:var(--s3)}.row>*{min-width:0}.row>label:not(:has(input,select,textarea)){margin:0}.row>p,.row>form,.row>.chip{margin:0}.grow{flex:1 1 140px}
    .big{font:650 40px/1.1 var(--display);font-variant-numeric:tabular-nums}.muted,small{color:var(--soft)}small{font-size:13px}
    .chip{display:inline-block;padding:3px 11px;border-radius:99px;background:color-mix(in srgb,var(--accent) 22%,transparent);font-size:13px}.chip:has(button){display:inline-flex;align-items:center;padding:0 0 0 14px;font-size:15px}
    .chip button{background:transparent;color:var(--soft);min-width:44px;padding:0 12px}.chip button:hover{color:var(--text);background:var(--fill)}
    .good{color:#7fe0a8}.warn{color:#f7c873}.bad{color:#ff9d95}.sr{position:absolute!important;width:1px;height:1px;overflow:hidden;clip-path:inset(50%);white-space:nowrap}
    button,input,select,textarea{font:inherit;color:inherit;border-radius:14px;border:1px solid var(--edge);background:rgba(255,255,255,.05);padding:9px 14px;min-height:44px;max-width:100%}
    button{cursor:default;font-weight:560;border-color:transparent;background:rgba(255,255,255,.115);border-radius:99px;padding:9px 18px;transition:transform .16s var(--ease),background .2s,box-shadow .3s}button:hover{background:rgba(255,255,255,.18)}button:active{transform:scale(.96)}
    button:disabled{opacity:.6}button:disabled:is([aria-pressed=true],[aria-selected=true],.good,.bad,.primary){opacity:1}button.primary{background:var(--accent);color:#04101f;box-shadow:0 0 30px -8px var(--accent)}button.primary:hover{background:color-mix(in srgb,var(--accent) 86%,white)}
    button.quiet{background:transparent;color:var(--soft)}button.quiet:hover{background:var(--fill);color:var(--text)}button.icon{width:44px;padding:0;flex:none}
    [aria-pressed=true],[aria-selected=true],[aria-current]:not([aria-current=false]){box-shadow:inset 0 0 0 2px var(--accent);font-weight:680}
    .wahl{display:inline-flex;flex-wrap:wrap;gap:2px;padding:3px;border-radius:26px;background:var(--fill);max-width:100%}.wahl>button{background:transparent;color:var(--soft)}
    .wahl>[aria-pressed=true],.wahl>[aria-selected=true]{background:color-mix(in srgb,var(--accent) 24%,transparent);color:var(--text)}
    :focus-visible{outline:3px solid var(--accent)!important;outline-offset:3px}input:not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color]),select,textarea{width:100%}
    .row>input:not([type=checkbox]):not([type=radio]),.row>select{width:auto;flex:1 1 120px}input::placeholder,textarea::placeholder{color:rgba(255,255,255,.6);opacity:1}
    label{display:block;color:var(--soft);font-size:14px;margin-bottom:var(--s2)}label>input,label>select,label>textarea{margin-top:var(--s1);font-size:16px;color:var(--text)}
    label:has(>input[type=checkbox]),label:has(>input[type=radio]){display:flex;align-items:center;min-height:44px;margin:0;color:var(--text);font-size:16px}
    select{appearance:none;-webkit-appearance:none;padding-right:34px;background-image:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='12' height='8' fill='none' stroke='white' stroke-width='2'%3E%3Cpath d='m1 1 5 5 5-5'/%3E%3C/svg%3E");background-repeat:no-repeat;background-position:right 13px center}
    input[type=checkbox],input[type=radio]{width:24px;height:24px;min-height:0;accent-color:var(--accent);flex:none;vertical-align:middle;margin:0 10px 0 0}
    input[type=range]{-webkit-appearance:none;appearance:none;width:100%;padding:0;border:0;background:transparent;min-height:44px}
    input[type=range]::-webkit-slider-runnable-track{height:4px;border-radius:9px;background:var(--edge)}
    input[type=range]::-webkit-slider-thumb{-webkit-appearance:none;width:26px;height:26px;margin-top:-11px;border-radius:50%;background:radial-gradient(circle,#fff 18%,var(--accent) 60%);box-shadow:0 0 22px 2px color-mix(in srgb,var(--accent) 60%,transparent)}
    input[type=color]{width:52px;padding:4px}
    progress{width:100%;height:8px;appearance:none;-webkit-appearance:none}progress::-webkit-progress-bar{background:var(--line);border-radius:9px}progress::-webkit-progress-value{background:var(--accent);border-radius:9px;transition:width .4s}
    table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}th{font-weight:560;color:var(--soft);font-size:14px;text-align:left}th,td{padding:10px 6px;border-bottom:1px solid var(--line)}tr:last-child td{border-bottom:0}
    ul,ol{padding-left:20px;margin:0 0 var(--s3)}.list{display:flex;flex-direction:column;list-style:none;padding:0;margin:0 0 var(--s3)}
    .item{display:flex;align-items:center;gap:var(--s3);padding:var(--s2) 0;min-height:44px;border-bottom:1px solid var(--line);min-width:0}.item:last-child{border-bottom:0}.item>.grow{overflow:hidden;text-overflow:ellipsis}
    .empty{text-align:center;color:var(--soft);padding:var(--s4) var(--s3);margin-inline:auto}svg,canvas,img{max-width:100%}svg text{font-family:-apple-system,sans-serif}
    .nest{position:relative;display:grid;place-content:center;justify-items:center;text-align:center;width:min(100%,var(--nest),max(180px,46vh));aspect-ratio:1;margin:0 auto var(--s4);isolation:isolate}
    .nest>*{position:relative;margin:0;text-shadow:0 0 14px #000,0 0 5px #000}.nest>.oskar-track{position:absolute;inset:0;width:100%;height:100%;z-index:-2;overflow:hidden}
    .nest:not([data-form=balken]):not([data-form=linie]):has(>:not(.oskar-track):not(.sr))::before{content:"";position:absolute;inset:22%;z-index:-1;border-radius:50%;background:radial-gradient(closest-side,rgba(0,0,0,.82) 35%,transparent)}
    .nest[data-form=balken],.nest[data-form=linie]{width:min(100%,calc(var(--nest)*1.7));aspect-ratio:auto;place-content:start center;padding-bottom:min(calc(var(--nest)*.8),56vw,max(150px,42vh))}
    .kern{display:grid;justify-items:center;gap:var(--s4);text-align:center}.kern>*{margin-bottom:0;max-width:100%}.kern>.row,.kern .wahl{justify-content:center}
    .werkbank{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.15fr);gap:var(--s5);align-items:center}.werkbank>.nest{margin-bottom:0}
    .waage{display:grid;grid-template-columns:minmax(0,1fr) auto minmax(0,1fr);gap:var(--s4);align-items:center}.waage>.nest{--nest:240px;width:min(var(--nest),calc(100vw - 48px));margin:0}.waage>:first-child:not(:has(input,select,textarea)){text-align:right}.werkbank>*,.waage>*{min-width:0;max-width:100%}
    .strom{position:relative;display:grid;gap:var(--s4);list-style:none;padding:0;margin:0 0 var(--s4)}.strom::before{content:"";position:absolute;left:8px;top:8px;bottom:8px;width:2px;border-radius:2px;background:linear-gradient(transparent,var(--accent) 12%,var(--accent) 88%,transparent);opacity:.5}
    .strom>*{position:relative;padding-left:36px;min-width:0}.strom>*::before{content:"";position:absolute;left:3px;top:7px;width:12px;height:12px;border-radius:50%;background:#000;box-shadow:0 0 0 2px var(--accent)}
    .strom>.jetzt::before{background:var(--accent);box-shadow:0 0 0 2px var(--accent),0 0 20px 5px color-mix(in srgb,var(--accent) 70%,transparent)}
    .sterne{display:flex;flex-wrap:wrap;gap:var(--s3) var(--s4);align-items:center;justify-content:center;margin-bottom:var(--s4)}
    .stern{display:grid;place-content:center;text-align:center;width:calc(84px + 84px*var(--g,.3));min-height:0;aspect-ratio:1;border-radius:50%;padding:var(--s2);line-height:1.25;background:radial-gradient(closest-side,color-mix(in srgb,var(--accent) 34%,transparent),color-mix(in srgb,var(--accent) 12%,transparent) 72%,transparent)}
    .buehne{display:grid;gap:var(--s3);margin-bottom:var(--s4)}.buehne>canvas,.buehne>svg{width:100%;touch-action:none}
    .leiste{position:sticky;bottom:0;display:flex;flex-wrap:wrap;gap:var(--s3);align-items:center;justify-content:center;padding:var(--s4) 0 var(--s2);margin:0;background:linear-gradient(transparent,#000 42%)}
    @media (max-width:640px){.werkbank,.waage{grid-template-columns:minmax(0,1fr)}.werkbank>.nest,.waage>.nest,.werkbank>:has(.nest),.waage>:has(.nest){order:-1}.werkbank>.nest,.waage>.nest{margin-inline:auto}.waage>:first-child{text-align:left}.nest{--nest:240px}}
    .oskar-wait body>*{opacity:0!important}.oskar-born{animation:oskar-born .85s var(--ease) both;animation-delay:var(--born,0s)}
    @keyframes oskar-born{from{opacity:0;filter:blur(9px) brightness(2.4)}55%{filter:blur(0) brightness(1.5)}to{opacity:1;filter:none}}
    [data-oskar-b=hid]{-webkit-mask:linear-gradient(transparent,transparent)!important;mask:linear-gradient(transparent,transparent)!important}
    [data-oskar-b=x],[data-oskar-b=y]{-webkit-mask:linear-gradient(90deg,#000 45%,transparent 55%) 100% 0/220% 100% no-repeat!important;mask:linear-gradient(90deg,#000 45%,transparent 55%) 100% 0/220% 100% no-repeat!important;animation:oskar-x var(--ob-ms,.6s) linear var(--ob-at,0s) both!important}
    [data-oskar-b=y]{-webkit-mask:linear-gradient(180deg,#000 45%,transparent 55%) 0 100%/100% 220% no-repeat!important;mask:linear-gradient(180deg,#000 45%,transparent 55%) 0 100%/100% 220% no-repeat!important;animation-name:oskar-y!important}
    @keyframes oskar-x{from{-webkit-mask-position:100% 0;mask-position:100% 0;filter:brightness(1.7)}to{-webkit-mask-position:0 0;mask-position:0 0;filter:brightness(1)}}
    @keyframes oskar-y{from{-webkit-mask-position:0 100%;mask-position:0 100%;filter:brightness(1.7)}to{-webkit-mask-position:0 0;mask-position:0 0;filter:brightness(1)}}
    [data-oskar-b=bare]{background:none!important;border-color:transparent!important;box-shadow:none!important}[data-oskar-b=bare]::before,[data-oskar-b=bare]::after{opacity:0!important}[data-oskar-b=lit]{transition:background-color .5s,border-color .5s,box-shadow .5s}
    #oskar-toast{position:fixed;left:50%;bottom:20px;transform:translate(-50%,12px);opacity:0;visibility:hidden;transition:.3s;background:#101a2c;box-shadow:0 0 34px -6px var(--accent);border-radius:99px;padding:11px 20px;pointer-events:none;z-index:90;max-width:90%}
    #oskar-toast.on{opacity:1;visibility:visible;transform:translate(-50%,0)}
    .oskar-ask{position:fixed;inset:0;display:grid;place-items:center;background:rgba(0,0,0,.72);z-index:95;padding:20px}.oskar-ask>div{background:#101a2c;box-shadow:0 0 60px -14px var(--accent);border-radius:26px;padding:24px;max-width:380px}
    ::-webkit-scrollbar{width:6px;height:6px}::-webkit-scrollbar-track,::-webkit-scrollbar-corner{background:transparent}::-webkit-scrollbar-thumb{background:color-mix(in srgb,var(--accent) 34%,transparent);border-radius:9px}
    @media (prefers-reduced-motion:reduce){*,*::before,*::after{transition:none!important;animation:none!important}}
    """

    /// Läuft vor dem Code des Werks. `window.__start` (Stand, Prüfmodus, Sprache) setzt die App davor.
    static let js = #"""
    (() => {
      const S = window.__start || {}, port = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.oskar;
      // Die echte Uhr, auch wenn Tests die Zeit vorspulen oder die Seite verdeckt ist
      const tick = performance.now.bind(performance), later = window.setTimeout.bind(window);
      const say = m => { try { port && port.postMessage(m) } catch (e) {} };
      const errors = [], tests = [], lang = S.lang || 'de-DE';
      // Der Baukasten selbst läuft immer auf der echten Uhr
      const setTimeout = window.setTimeout.bind(window), clearTimeout = window.clearTimeout.bind(window);
      // Im Selbsttest hat das Werk eine eigene Uhr: t.wait spult vor, ein Timer von 25 Minuten ist sofort durch
      const clock = S.test ? (() => {
        const Real = window.Date, perf = performance.now.bind(performance), jobs = new Map(); let skew = 0, id = 1e6, grain = 16;
        const now = () => Real.now() + skew;
        const add = (fn, ms, every, frame, args) => { ms = Math.max(frame ? grain : 1, Number(ms) || 0); jobs.set(++id, { fn, due: now() + ms, every: every ? Math.max(4, ms) : 0, frame, args }); return id };
        const drop = i => { jobs.delete(i) };
        const run = () => { for (const [i, j] of [...jobs].sort((a, b) => a[1].due - b[1].due)) while (jobs.has(i) && j.due <= now()) {
            if (j.every) j.due += j.every; else jobs.delete(i);
            try { if (typeof j.fn === 'function') j.fn(...(j.frame ? [perf() + skew] : j.args)) } catch (e) { note(e && e.message || e) } } };
        window.Date = new Proxy(Real, { construct: (T, a, N) => Reflect.construct(T, a.length ? a : [now()], N === window.Date ? T : N), get: (T, k) => k === 'now' ? now : Reflect.get(T, k) });
        performance.now = () => perf() + skew;
        window.setTimeout = (f, ms, ...a) => add(f, ms, false, false, a); window.setInterval = (f, ms, ...a) => add(f, ms, true, false, a);
        window.requestAnimationFrame = f => add(f, 0, false, true); window.clearTimeout = window.clearInterval = window.cancelAnimationFrame = drop;
        const pump = () => { run(); setTimeout(pump, 16) }; setTimeout(pump, 16);
        // Kurz Luft holen über eine Nachricht: Timer werden in verdeckten Ansichten gedrosselt
        const breath = () => new Promise(r => { const c = new MessageChannel(); c.port1.onmessage = () => { c.port1.close(); r() }; c.port2.postMessage(0) });
        return { frame: () => { skew += grain + 1; run() },
          go: async ms => { const end = now() + ms, began = Real.now(); grain = Math.max(16, ms / 900);
            for (let n = 1; now() < end; n++) { let next = end; for (const j of jobs.values()) next = Math.min(next, j.due); skew += Math.max(0, next - now()); run(); await null; if (n % 100 === 0) { await breath(); if (Real.now() - began > 4500) break } } grain = 16 } } })() : null;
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
      const seen = e => { const r = e.getBoundingClientRect(), c = getComputedStyle(e); return r.width > 1 && r.height > 1 && c.visibility !== 'hidden' && c.opacity !== '0' && (!e.checkVisibility || e.checkVisibility()) };
      const NS = 'http://www.w3.org/2000/svg', colors = ['var(--accent)', 'var(--c2)', 'var(--c3)', 'var(--c4)', '#ff9189', '#9fb4ff'];
      const esc = t => String(t == null ? '' : t).replace(/[&<>"']/g, c => '&#' + c.charCodeAt(0) + ';');
      const num = (v, d) => { v = Number(v); if (!isFinite(v)) v = 0; return new Intl.NumberFormat(lang, d == null ? { maximumFractionDigits: 2 } : { minimumFractionDigits: d, maximumFractionDigits: d }).format(v) };
      // Diagramme in echter Größe: Schrift bleibt überall gleich groß, bei neuer Breite wird neu gezeichnet
      const drawn = new WeakMap(), sized = new ResizeObserver(l => { for (const { target: e } of l) { const d = drawn.get(e); if (d && Math.abs(e.clientWidth - d.w) > 8) chart(e, d.o) } });
      function chart(el, o) {
        el = typeof el === 'string' ? document.querySelector(el) : el; if (!el) throw new Error('oskar.chart: Element fehlt');
        const width = el.clientWidth || 600; drawn.set(el, { o, w: width }); sized.observe(el);
        const labels = o.labels || [], unit = o.unit ? ' ' + o.unit : '';
        const series = (o.series || [{ name: '', values: o.values || [] }]).map(s => ({ name: s.name || '', values: (s.values || []).map(v => isFinite(+v) ? +v : 0) }));
        const val = v => num(v, v % 1 && /^[€$£]$/.test(o.unit || '') ? 2 : undefined) + unit;
        const all = series.flatMap(s => s.values), n = Math.max(labels.length, ...series.map(s => s.values.length));
        if (!all.length || (o.type === 'donut' && !all.some(v => v > 0))) { el.innerHTML = '<div class="empty">Noch keine Daten</div>'; return }
        const table = `<table class="sr"><caption>${esc(o.label || 'Diagramm')}</caption>${Array.from({ length: Math.min(n, 60) }, (_, i) => `<tr><th scope="row">${esc(labels[i])}</th>${series.map(s => `<td>${esc((s.name ? s.name + ': ' : '') + val(s.values[i] || 0))}</td>`).join('')}</tr>`).join('')}</table>`;
        let g = '';
        if (o.type === 'donut') {
          const v = series[0].values.map(x => Math.max(0, x)), sum = v.reduce((a, b) => a + b, 0), R = 92, C = 2 * Math.PI * R, legend = []; let at = 0;
          v.forEach((x, i) => { const p = x / sum; if (!p) return; g += `<circle cx="130" cy="130" r="${R}" fill="none" stroke="${colors[i % 6]}" stroke-width="24" stroke-dasharray="${Math.max(.5, p * C - 4)} ${C}" stroke-dashoffset="${-at * C}" transform="rotate(-90 130 130)"><title>${esc(labels[i])}: ${esc(val(x))}</title></circle>`; at += p;
            legend.push([labels[i], val(x), i]) });
          g += `<text x="130" y="139" text-anchor="middle" fill="var(--text)" font-size="26" font-weight="600">${num(sum, sum % 1 ? 2 : 0)}</text>`;
          el.innerHTML = `<div class="row"><svg viewBox="0 0 260 260" style="width:210px;flex:0 1 210px" aria-hidden="true">${g}</svg><div style="flex:1 1 170px">${legend.map(l => `<div class="item"><span aria-hidden="true" style="width:12px;height:12px;border-radius:9px;background:${colors[l[2] % 6]};flex:none"></span><span class="grow">${esc(l[0])}</span><b style="white-space:nowrap">${esc(l[1])}</b></div>`).join('')}</div></div>`; return
        }
        const W = Math.max(240, width), H = Math.round(Math.max(180, Math.min(280, W * .46)));
        let hi = Math.max(0, ...all), lo = Math.min(0, ...all); if (hi === lo) hi = lo + 1;
        const step = (() => { const r = (hi - lo) / 4, p = 10 ** Math.floor(Math.log10(r)), m = r / p; return (m <= 1 ? 1 : m <= 2 ? 2 : m <= 5 ? 5 : 10) * p })();
        hi = Math.ceil(hi / step) * step; lo = Math.floor(lo / step) * step;
        const L = 54, T = 18, B = 30, y = v => T + (H - T - B) * (1 - (v - lo) / (hi - lo));
        for (let v = lo; v <= hi + step / 2; v += step) g += `<line x1="${L}" x2="${W}" y1="${y(v)}" y2="${y(v)}" stroke="var(--line)"/><text x="${L - 8}" y="${y(v) + 4}" text-anchor="end" fill="var(--soft)" font-size="12">${new Intl.NumberFormat(lang, { notation: Math.abs(hi) >= 10000 ? 'compact' : 'standard', maximumFractionDigits: 2 }).format(v)}</text>`;
        const slot = (W - L) / n, room = Math.max(1, Math.floor((W - L) / 62)), every = Math.ceil(n / room), chars = Math.max(4, Math.floor(slot * every / 7));
        const short = i => { const t = String(labels[i] == null ? '' : labels[i]); return t.length > chars ? t.slice(0, chars - 1) + '…' : t };
        const line = o.type === 'line', X = i => line && n > 1 ? L + 8 + i * (W - L - 20) / (n - 1) : L + slot * (i + .5);
        for (let i = 0; i < n; i++) if (i % every === 0) g += `<text x="${X(i)}" y="${H - 9}" text-anchor="${line && n > 1 && i === n - 1 ? 'end' : line && n > 1 && i === 0 ? 'start' : 'middle'}" fill="var(--soft)" font-size="12">${esc(short(i))}</text>`;
        const dash = ['', '9 6', '2 6', '14 5 2 5', '5 4', '18 6'];
        series.forEach((s, k) => { const c = colors[k % 6];
          if (line) { const p = s.values.map((v, i) => [X(i), y(v)]);
            g += `<polyline points="${p.map(q => q.join()).join(' ')}" fill="none" stroke="${c}" stroke-width="3" stroke-dasharray="${dash[k % 6]}" stroke-linejoin="round" stroke-linecap="round"/>`; if (n <= 40) p.forEach((q, i) => { g += `<circle cx="${q[0]}" cy="${q[1]}" r="4" fill="${c}"><title>${esc(labels[i])}: ${esc(val(s.values[i]))}</title></circle>` })
          } else { const w = Math.min(54, slot * .7 / series.length);
            s.values.forEach((v, i) => { const x = L + slot * (i + .5) - w * series.length / 2 + k * w, a = y(Math.max(0, v)), h = Math.max(1, Math.abs(y(v) - y(0))); g += `<rect x="${x + 1}" y="${a}" width="${Math.max(1, w - 2)}" height="${h}" rx="${Math.min(6, w / 4)}" fill="${c}"><title>${esc(labels[i])}: ${esc(val(v))}</title></rect>`;
              if (series.length === 1 && v >= 0 && slot > 44) g += `<text x="${x + w / 2}" y="${a - 5}" text-anchor="middle" fill="var(--text)" font-size="12">${num(v, v % 1 ? 1 : 0)}</text>` }) } });
        el.innerHTML = `<svg viewBox="0 0 ${W} ${H}" width="${W}" height="${H}" style="display:block" aria-hidden="true">${g}</svg>` + table + (series.length > 1 ? `<div class="row" style="margin:6px 0 0">${series.map((s, k) => `<small><svg width="26" height="8" aria-hidden="true" style="vertical-align:middle"><path d="M1 4h24" stroke="${colors[k % 6]}" stroke-width="${line ? 3 : 8}" stroke-dasharray="${line ? dash[k % 6] : ''}"/></svg> ${esc(s.name)}</small>`).join('')}</div>` : '');
      }

      // Der Platz des Schwarms im Werk: seine Form als feine Linie zeichnen (auch ohne Schwarm lesbar) und der App melden, wo er sitzen soll.
      // Die Maße hier und in SwarmForm (Swift) müssen übereinstimmen.
      const FORMS = ['kugel', 'ring', 'welle', 'balken', 'linie'], nest = () => document.querySelector('.nest');
      const unit01 = v => Math.max(0, Math.min(1, isFinite(+v) ? +v : 0));
      let told = '', asked = false;
      const shape = e => { const d = e.dataset, form = FORMS.includes(d.form) ? d.form : 'kugel', raw = (d.values || '').split(/[;,\s]+/).filter(Boolean).map(Number).filter(isFinite).slice(0, 40);
        let values = []; if (form === 'balken') { const v = raw.slice(0, 12), span = Math.max(...v, 0) - Math.min(...v, 0); values = v.map(x => span > 0 ? x / span : 0) }
        if (form === 'linie' && raw.length > 1) { const lo = Math.min(...raw), hi = Math.max(...raw); values = raw.map(v => hi > lo ? (v - lo) / (hi - lo) : .5) }
        return { form, values, value: d.value === undefined || d.value === '' ? (form === 'kugel' ? 1 : 0) : unit01(d.value) } };
      // Bei Balken und Linie steht der Text oben, der Schwarm darunter
      const ground = (e, f) => { const r = e.getBoundingClientRect(); if (f !== 'balken' && f !== 'linie') return { left: 0, top: 0, width: r.width, height: r.height };
        let top = 0; for (const c of e.children) if (!c.matches('.oskar-track,.sr')) top = Math.max(top, c.getBoundingClientRect().bottom - r.top); return { left: 0, top, width: r.width, height: Math.max(40, r.height - top) } };
      const outline = e => { const { form, values, value } = shape(e), b = ground(e, form), W = b.width, H = b.height, u = Math.min(W, H) * .42, cx = W / 2, cy = b.top + H / 2, X = .98 * Math.min(3.2, Math.max(1, W / H)); if (W < 20) return;
        const x = v => (cx + v * u).toFixed(1), y = v => (cy - v * u).toFixed(1), len = v => Math.max(0, v * u).toFixed(1); let g = '';
        const names = (e.dataset.labels || '').split('|');
        if (form === 'ring') { const r = .92 * u, C = 2 * Math.PI * r; g = `<circle cx="${cx}" cy="${cy}" r="${r}" fill="none" stroke="var(--line)" stroke-width="2"/><circle cx="${cx}" cy="${cy}" r="${r}" fill="none" stroke="var(--accent)" stroke-width="3" stroke-linecap="round" stroke-dasharray="${value * C} ${C}" transform="rotate(-90 ${cx} ${cy})" ${value ? '' : 'opacity="0"'}/>` }
        if (form === 'welle') { const r = .92 * u, top = r * (1 - 2 * value), half = Math.sqrt(Math.max(0, r * r - top * top)); g = `<circle cx="${cx}" cy="${cy}" r="${r}" fill="none" stroke="var(--edge)" stroke-width="1.5"/>` + (value > 0 && value < 1 ? `<path d="M${cx - half} ${cy + top}H${cx + half}" stroke="var(--accent)" stroke-width="3" stroke-linecap="round"/>` : '') }
        if (form === 'balken') { const n = values.length, slot = 2 * X / Math.max(1, n), w = Math.min(.62 * slot, .34), zero = Math.max(0, -Math.min(0, ...values)); if (zero) g += `<path d="M${x(-X)} ${y(-.74 + 1.5 * zero)}H${x(X)}" stroke="var(--soft)"/>`; values.forEach((v, i) => { const m = -X + slot * (i + .5), h = Math.max(.03, 1.5 * Math.abs(v)); g += `<rect x="${x(m - w / 2)}" y="${y(-.74 + 1.5 * zero + (v < 0 ? 0 : h))}" width="${len(w)}" height="${len(h)}" rx="${Math.min(6, w * u / 4)}" fill="color-mix(in srgb,var(--accent) 16%,transparent)" stroke="var(--accent)" stroke-width="1.5"/>`;
          if (names[i] && slot * u > 34) { const t = names[i], fit = Math.floor(slot * u / 7); g += `<text x="${x(m)}" y="${y(-.74) * 1 + 18}" text-anchor="middle" fill="var(--soft)" font-size="12">${esc(t.length > fit ? t.slice(0, fit - 1) + '…' : t)}</text>` } }) }
        if (form === 'linie' && values.length > 1) { g = `<path d="M${x(-X)} ${y(-.8)}H${x(X)}" stroke="var(--line)"/><polyline points="${values.map((v, i) => x(-X + 2 * X * i / (values.length - 1)) + ',' + y(-.74 + 1.5 * v)).join(' ')}" fill="none" stroke="var(--accent)" stroke-width="2.5" stroke-linejoin="round" stroke-linecap="round"/>`;
          if (names[0]) g += `<text x="${x(-X)}" y="${y(-.8) * 1 + 18}" fill="var(--soft)" font-size="12">${esc(names[0].slice(0, 16))}</text><text x="${x(X)}" y="${y(-.8) * 1 + 18}" text-anchor="end" fill="var(--soft)" font-size="12">${esc(String(names[names.length - 1]).slice(0, 16))}</text>` }
        let s = e.querySelector(':scope>.oskar-track'); if (!s) { s = document.createElementNS(NS, 'svg'); s.setAttribute('class', 'oskar-track'); s.setAttribute('aria-hidden', 'true'); e.prepend(s) }
        const key = W + 'x' + H + g; if (s.__key !== key) { s.__key = key; s.setAttribute('viewBox', `0 0 ${W} ${e.getBoundingClientRect().height}`); s.innerHTML = g } };
      const settle = () => { const e = nest(); let m = { kind: 'nest', gone: true };
        if (e && seen(e)) { outline(e); if (!e.hasAttribute('role')) e.setAttribute('role', 'group'); if (e.dataset.label) e.setAttribute('aria-label', e.dataset.label);
          const s = shape(e), b = ground(e, s.form), r = e.getBoundingClientRect(), W = innerWidth || 1, H = innerHeight || 1, f = v => Math.round(v * 1e4) / 1e4;
          m = { kind: 'nest', x: f(r.left / W), y: f((r.top + b.top) / H), w: f(b.width / W), h: f(b.height / H), form: s.form, value: f(s.value), values: s.values.map(f) } }
        const k = JSON.stringify(m); if (k !== told) { told = k; if (!S.test) say(m) } };
      const soon = () => { if (!asked) { asked = true; requestAnimationFrame(() => { asked = false; settle() }) } };
      const form = (o, at) => { const e = at ? (typeof at === 'string' ? document.querySelector(at) : at) : nest(); if (!e) throw new Error('oskar.form: Es gibt kein Element mit class="nest"');
        const d = e.dataset, put = (k, v) => { if (v !== undefined && v !== null && d[k] !== String(v)) d[k] = v };
        if (o.form && !FORMS.includes(o.form)) throw new Error('oskar.form: Form „' + o.form + '“ gibt es nicht (' + FORMS.join(', ') + ')');
        put('form', o.form); if (o.value !== undefined) put('value', unit01(o.value)); if (o.values) put('values', o.values.map(v => isFinite(+v) ? +v : 0).join(' ')); if (o.labels) put('labels', o.labels.map(l => String(l).replace(/\|/g, '/')).join('|')); put('label', o.label);
        S.test ? settle() : soon() };

      // Muss schon dastehen, bevor Text hineinkommt – sonst lesen Vorleser die erste Meldung nicht
      const toaster = () => { let e = document.getElementById('oskar-toast'); if (!e) { e = document.createElement('div'); e.id = 'oskar-toast'; e.setAttribute('role', 'status'); document.body.append(e) } return e };
      const oskar = {
        load: d => { d = d === undefined ? {} : d; const s = S.data; return s && typeof s === 'object' ? (Array.isArray(s) || Array.isArray(d) ? clone(s) : Object.assign(clone(d), clone(s))) : clone(d) },
        save: v => { const t = JSON.stringify(v); if (t === undefined) return; if (t.length > 2e6) return note('Zu viele Daten zum Speichern'); S.data = JSON.parse(t); if (!S.test) say({ kind: 'save', data: t }) },
        chart, form, esc, calm: matchMedia('(prefers-reduced-motion:reduce)').matches, number: num, id: () => Math.random().toString(36).slice(2, 10),
        money: (v, c) => new Intl.NumberFormat(lang, { style: 'currency', currency: c || 'EUR' }).format(isFinite(+v) ? +v : 0),
        date: (d, o) => { d = new Date(d); return isNaN(d) ? '–' : new Intl.DateTimeFormat(lang, o || { weekday: 'short', day: 'numeric', month: 'short' }).format(d) },
        parse: t => { t = String(t == null ? '' : t).replace(/[^\d,.\-]/g, ''); const c = t.lastIndexOf(','), p = t.lastIndexOf('.');
          if (c > -1 && p > -1) t = c > p ? t.replace(/\./g, '').replace(',', '.') : t.replace(/,/g, ''); else if (c > -1) t = t.replace(',', '.'); const n = parseFloat(t); return isFinite(n) ? n : 0 },
        toast: t => { const e = toaster(); e.textContent = t; e.classList.add('on'); clearTimeout(toastTimer); toastTimer = setTimeout(() => e.classList.remove('on'), Math.min(7000, 2600 + String(t).length * 45)) },
        confirm: q => S.test ? Promise.resolve(true) : new Promise(done => { const o = document.createElement('div'), was = document.activeElement; o.className = 'oskar-ask'; o.innerHTML = `<div role="alertdialog" aria-modal="true" aria-labelledby="oskar-ask-text"><p id="oskar-ask-text">${esc(q)}</p><div class="row" style="justify-content:flex-end;margin:0"><button class="quiet">Abbrechen</button><button class="primary">Ja</button></div></div>`;
          const end = v => { o.remove(); removeEventListener('keydown', key, true); if (was && was.isConnected && was.focus) was.focus(); done(v) };
          const [no, yes] = o.querySelectorAll('button'), key = e => { if (e.key === 'Escape') { e.stopPropagation(); end(false) } if (e.key === 'Tab') { e.preventDefault(); (document.activeElement === yes ? no : yes).focus() } }; addEventListener('keydown', key, true);
          no.onclick = () => end(false); yes.onclick = () => end(true); document.body.append(o); yes.focus() }),
        swarm: g => { const n = Date.now(); if (S.test || n - last < 1500) return; last = n; say({ kind: 'swarm', gesture: String(g) }) },
        test: (name, f) => { if (S.test) tests.push([String(name), f]) }
      };
      Object.defineProperty(window, 'oskar', { value: Object.freeze(oskar), writable: false });
      const find = s => { const e = typeof s === 'string' ? document.querySelector(s) : s; if (!e) throw new Error('Element fehlt: ' + s); return e };
      // Der Schwarm ist dabei, wo die Prüfung gerade wirklich drückt
      const here = e => { const r = e.getBoundingClientRect(), W = innerWidth || 1, H = innerHeight || 1; if (r.width > 0 && r.top < H && r.bottom > 0) say({ kind: 'work', x: r.left / W, y: r.top / H, w: r.width / W, h: r.height / H }) };
      const t = {
        fill: async (s, v) => { const e = find(s); here(e); e.focus && e.focus(); if (e.type === 'checkbox' || e.type === 'radio') { if (e.checked !== !!v) e.click() } else { e.value = v; e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true })) } await wait(20) },
        click: async s => { const e = find(s); if (e.disabled) throw new Error('Knopf ist gesperrt: ' + s); here(e); e.click(); if (clock) clock.frame(); await wait(60) },
        text: s => find(s).textContent.trim().replace(/\s+/g, ' '), count: s => document.querySelectorAll(s).length, wait: async ms => { ms = Math.max(0, Number(ms) || 0); await wait(Math.min(ms, 150)); if (clock && ms > 150) await clock.go(ms - 150); await wait(20) },
        expect: (ok, m) => { if (!ok) throw new Error(m || 'Erwartung nicht erfüllt') }
      };
    \#(CreationCare.js)
      // Regeln und Platz des Schwarms laufend nachziehen, wenn sich etwas ändert
      let pending = 0;
      const tend = () => { if (pending) return; pending = setTimeout(() => { pending = 0; try { care.heal() } catch (e) {} settle() }, 140) };
      const begin = () => { toaster(); try { care.heal() } catch (e) {} settle();
        new MutationObserver(tend).observe(document.body, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ['class', 'hidden', 'disabled', 'data-form', 'data-value', 'data-values', 'data-label'] });
        new ResizeObserver(soon).observe(document.body); const n = nest(); if (n) new ResizeObserver(soon).observe(n);
        addEventListener('scroll', soon, { capture: true, passive: true }); addEventListener('resize', soon) };
      if (S.born) document.documentElement.classList.add('oskar-wait');
      document.readyState === 'loading' ? addEventListener('DOMContentLoaded', begin) : begin();
      // Berührung: Funken fliegen vom Element zum Schwarm, auch wenn OSKAR selbst bedient
      let touched = 0;
      const touch = e => { const c = e.target && e.target.closest && e.target.closest(care.ACTIVE + ',label'), n = Date.now(); if (S.test || !c || n - touched < 140) return; const r = c.getBoundingClientRect(); if (r.width < 1) return; touched = n; const W = innerWidth || 1, H = innerHeight || 1; say({ kind: 'touch', x: r.left / W, y: r.top / H, w: r.width / W, h: r.height / H }) };
      addEventListener('click', touch, true); addEventListener('change', touch, true);
      // Teile, die nacheinander aus dem Schwarm hervortreten: vom Nest nach außen
      const arrive = () => { told = ''; settle(); const root = document.documentElement; if (!root.classList.contains('oskar-wait')) return; let box = document.body, kids; for (let i = 0; i < 3; i++) { kids = [...box.children].filter(e => !/^(SCRIPT|STYLE)$/.test(e.tagName) && e.id !== 'oskar-toast'); if (kids.length !== 1 || kids[0].matches('.nest,.card,canvas,svg')) break; box = kids[0] }
        const n = nest(), o = (n || document.body).getBoundingClientRect(), far = Math.hypot(innerWidth, innerHeight) || 1;
        for (const e of kids.slice(0, 40)) { const r = e.getBoundingClientRect(), d = Math.hypot(r.left + r.width / 2 - o.left - o.width / 2, r.top + r.height / 2 - o.top - o.height / 2) / far; e.style.setProperty('--born', Math.min(.7, d * 1.1).toFixed(2) + 's'); e.classList.add('oskar-born');
          setTimeout(() => { e.classList.remove('oskar-born'); e.style.removeProperty('--born') }, 1700) }
        root.classList.remove('oskar-wait'); settle() };
      if (S.born) setTimeout(arrive, 3500);
      // Beim Entstehen: die wirklichen Teile der Seite. Was neu ist, bleibt verdeckt, bis ein Trupp des Schwarms darüberstreicht (`uncover`).
      // Verdeckt wird mit einer Maske, damit Prüfung und Tests das Teil trotzdem sehen; als Merkmal statt Klasse, damit kein Beobachter anspringt.
      const B = { state: new Map(), split: new Set(), els: new Map() };
      const ATOM = 'button,input,select,textarea,canvas,svg,table,img,h1,h2,h3,h4,h5,h6,p,label,li,summary,output,progress,meter,hr,.nest,.big';
      const mark = (e, v) => { if (v) { if (e.dataset.oskarB !== v) e.dataset.oskarB = v } else if (e.dataset.oskarB) delete e.dataset.oskarB };
      const dress = (e, k) => { const s = B.state.get(k); if (!s || s === 'done') return mark(e, ''); if (s === 'hid') return mark(e, 'hid');
        const gone = tick() - s.at; if (gone >= s.ms) { B.state.set(k, 'done'); return mark(e, '') }
        e.style.setProperty('--ob-ms', s.ms + 'ms'); e.style.setProperty('--ob-at', -gone + 'ms'); mark(e, s.down ? 'y' : 'x') };
      addEventListener('animationend', e => { if (/^oskar-[xy]$/.test(e.animationName)) { mark(e.target, ''); e.target.style.removeProperty('--ob-ms'); e.target.style.removeProperty('--ob-at') } }, true);
      const units = o => { const W = innerWidth || 1, H = innerHeight || 1, out = [], times = {}; B.els.clear();
        for (const k of o.built || []) if (!B.state.has(k)) B.state.set(k, 'done'); for (const k of o.split || []) B.split.add(k);
        const walk = (box, path, ups) => { const nth = {}; let any = false;
          for (const e of box.children) { if (/^(SCRIPT|STYLE|TEMPLATE|LINK|BR|OPTION|DIALOG)$/.test(e.tagName) || e.id === 'oskar-toast' || e.matches('.oskar-track,.sr')) continue;
            const tag = e.tagName.toLowerCase(), n = nth[tag] = (nth[tag] || 0) + 1; let k = path + '>' + (e.id ? '#' + e.id : tag + n);
            if (getComputedStyle(e).display === 'contents') { any = walk(e, k, ups) || any; continue }
            if (!seen(e)) continue;
            const own = [...e.childNodes].some(c => c.nodeType === 3 && c.data.trim()), atom = e.matches(ATOM) || own || !e.children.length || (e.children.length > 10 && !B.split.has(k) && !e.querySelector('.nest'));
            if (!atom) { B.split.add(k); const c = getComputedStyle(e), shell = o.bare && (c.backgroundImage !== 'none' || !/^(transparent|rgba\(.*, 0\))$/.test(c.backgroundColor) || parseFloat(c.borderTopWidth) > 0 || c.boxShadow !== 'none' || !/^(none|normal)$/.test(getComputedStyle(e, '::before').content));
              const lit = walk(e, k, shell ? [...ups, e] : ups); if (shell) mark(e, lit ? '' : 'bare'); any = any || lit; continue }
            if (o.text) { const t = tag + ':' + (e.innerText || e.value || '').trim().replace(/\s+/g, ' ').slice(0, 80); times[t] = (times[t] || 0) + 1; k = t + ':' + times[t] }
            const r = e.getBoundingClientRect(), on = r.top < H - 6 && r.bottom > 4 && r.width > 3;
            if (!B.state.has(k)) B.state.set(k, o.fresh && on && out.length < 70 ? 'hid' : 'done'); else if (!on && B.state.get(k) === 'hid') B.state.set(k, 'done');
            dress(e, k); B.els.set(k, [e, ups]); const s = B.state.get(k); if (s !== 'hid') any = true;
            if (on && out.length < 70) out.push({ k, x: r.left / W, y: Math.max(0, r.top) / H, w: r.width / W, h: (Math.min(H, r.bottom) - Math.max(0, r.top)) / H, b: s !== 'hid', n: e.matches('.nest') }) }
          return any };
        walk(document.body, '', []); return { units: out, split: [...B.split].slice(0, 400) } };
      const uncover = (k, ms, down) => { if (B.state.get(k) !== 'hid') return; B.state.set(k, ms > 0 && !oskar.calm ? { at: tick(), ms, down } : 'done'); const f = B.els.get(k); if (!f) return;
        if (f[0].isConnected) dress(f[0], k); later(() => { const g = B.els.get(k); if (g) dress(g[0], k) }, ms + 40); for (const u of f[1]) if (u.dataset.oskarB === 'bare') mark(u, 'lit') };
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
      // Loslaufen lassen oder anhalten: den passenden Knopf finden, drücken und nachsehen, ob wirklich etwas geschah
      const GO = /(^|[^\p{L}])(start\p{L}*|beginn\p{L}*|los|losgeht\p{L}*|play|abspielen|begin|go|▶)(?!\p{L})/iu, ON = /(^|[^\p{L}])(weiter|fortsetzen|weitermachen|resume|continue)(?!\p{L})/iu,
        HALT = /(^|[^\p{L}])(paus\p{L}*|stopp?\p{L}*|anhalten|beenden|⏸)(?!\p{L})/iu, NOT = /zurücksetz|reset|speicher|eintrag|hinzufüg|lösch|entfern|startwert|startdatum|startkapital/i;
      const press = async start => { const all = usable().filter(e => kind(e) === 'Knopf' && !e.disabled && !NOT.test(label(e))), look = () => document.body.innerText + usable().map(e => label(e) + e.disabled).join() + ((nest() || {}).dataset ? JSON.stringify({ ...nest().dataset }) : '');
        const rank = e => (GO.test(label(e)) ? 0 : 2) + (e.matches('.primary') ? 0 : 1), go = all.filter(e => GO.test(label(e)) || ON.test(label(e))).sort((a, b) => rank(a) - rank(b)), halt = all.filter(e => HALT.test(label(e)));
        const pick = start ? go[0] : halt[0], both = pick && GO.test(label(pick)) && HALT.test(label(pick));
        if (!pick) return { state: start ? (halt.length ? 'running' : 'none') : 'none', ...describe() };
        // Ein Knopf für beides: erst sehen, ob schon etwas läuft
        if (both) { const a = look(); await wait(1200); if ((look() !== a) === start) return { state: start ? 'running' : 'none', ...describe() } }
        const name = label(pick), was = look(); pick.click(); let state = 'dead';
        for (let i = 0; i < 25; i++) { await wait(100); if (look() !== was) { state = 'done'; break } }
        await wait(200); return { state, button: name, ...describe() } };
      Object.defineProperty(window, '__oskar', { value: Object.freeze({
        describe, use, press, arrive, units: o => JSON.stringify(units(o || {})), uncover, nest: () => !!nest(),
        rects: () => { const W = innerWidth || 1, H = innerHeight || 1, out = [];
          for (const e of document.querySelectorAll('.nest,.card,.stern,h1,h2,.big,button,input,select,textarea,canvas,svg,table')) { if (out.length > 17) break; if (e.matches('.oskar-track,.sr') || (e.closest('.nest') && !e.matches('.nest')) || (e.closest('svg') !== null && e.tagName !== 'svg')) continue;
            const r = e.getBoundingClientRect(); if (!seen(e) || r.top > H - 6 || r.bottom < 4 || r.width < 14) continue; out.push([r.left / W, Math.max(0, r.top) / H, r.width / W, (Math.min(H, r.bottom) - Math.max(0, r.top)) / H, e.matches('.nest,.stern,button.icon') ? 1 : 0]) } return out },
        check: async () => { await wait(180); const bad = []; care.heal(); settle(); const design = care.audit();
          const text = document.body.innerText.trim(); if (text.length < 2 && !document.querySelector('canvas,svg')) bad.push('Die Seite ist leer.');
          if (wide() > 4) bad.push('Der Inhalt ist ' + wide() + ' Punkte breiter als die Ansicht (seitliches Scrollen).');
          for (const [name, f] of tests.slice(0, 8)) { try { await Promise.race([f(t), wait(5000).then(() => { throw new Error('dauert zu lange') })]) } catch (e) { bad.push('Test „' + name + '“: ' + (e && e.message || e)) } }
          if (!tests.length) for (const b of [...document.querySelectorAll('button')].slice(0, 15)) if (b.isConnected && !b.disabled && seen(b)) { b.click(); await wait(40) }
          await wait(120); if (wide() > 4 && !bad.some(b => b.includes('breiter'))) bad.push('Nach der Bedienung ist der Inhalt ' + wide() + ' Punkte zu breit.');
          care.heal(); settle(); for (const m of care.audit()) if (!design.includes(m)) design.push(m);
          return { problems: [...errors, ...bad].slice(0, 8), design: design.slice(0, 6), nest: !!nest(), tests: tests.length, alive: text.length > 1 || !!document.querySelector('canvas,svg') } },
        // Dieselben Regeln in einer anderen Breite, ohne etwas zu bedienen
        audit: async () => { await wait(160); care.heal(); settle(); const m = care.audit(); if (wide() > 4) m.unshift('Der Inhalt ist ' + wide() + ' Punkte breiter als die Ansicht (seitliches Scrollen).'); return { design: m.slice(0, 5) } }
      }), writable: false });
    })();
    """#

    /// Vollständige Seite aus dem Code des Werks. `born`: Der Inhalt wartet unsichtbar, bis die Bühne ihn hervortreten lässt.
    @MainActor
    static func page(_ code: String, data: String?, test: Bool, born: Bool = false, palette: CreationPalette, language: String) -> String {
        // Der Stand steht als Text im Skript: „<“ und Zeilentrenner entschärfen, damit er dort nie etwas beenden kann
        let safe = (data ?? "null").replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        let lang = language.filter { $0.isLetter || $0 == "-" }
        let head = "<style>\(css)\n:root{\(palette.css)}</style>"
            + "<script>window.__start={test:\(test),born:\(born),lang:\"\(lang)\",data:\(safe)};</script><script>\(js)</script>"
        return CreationLock.sealed(head: head, body: code, language: lang)
    }
}
