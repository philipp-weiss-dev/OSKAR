import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
import WebKit
#if os(macOS)
import AppKit
#endif

/// Alles, was auf einer Seite außer dem Text noch steckt: Bilder und Logos (auch nachgeladene, Hintergründe und SVG),
/// Farben, Schriften und Stile, Quelltext, Links, Tabellen und Metadaten. Läuft in der offenen Seite mit deren Anmeldung.
@MainActor
final class PageExtract {
    struct Failure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
    struct Picture {
        var url = "", kind = "", alt = "", place = "", svg = ""
        var width = 0, height = 0, logo = 0
        /// Im Dokument markiert – lässt sich notfalls vom Bildschirm abnehmen.
        var marked = false
        /// Maße so, wie das Bild auf der Seite erscheint – die Datei kann größer sein.
        var scaled = false
    }

    private unowned let web: WKWebView
    private var pictures: [Picture] = []
    /// Seite, zu der `pictures` gehört.
    private var source: URL?
    /// Gespeicherte Dateien dieser Sitzung: Adresse und Dateiname → Ort. create_file findet Bilder darüber wieder.
    private nonisolated static let places = OSAllocatedUnfairLock(initialState: [String: URL]())
    nonisolated static func saved(_ key: String) -> URL? { places.withLock { $0[key] } }
    /// Zuletzt aufgenommenes oder gespeichertes Bild (JPEG) – sehende Modelle bekommen es gleich mit.
    static var preview: (jpeg: Data, width: Int, height: Int)?

    init(_ web: WKWebView) { self.web = web }

    func forget() { pictures = []; source = nil }

    // MARK: Skripte

    /// Eigene Skriptwelt: gleiche Seite, aber deren Skripte können unsere nicht verbiegen.
    private func js(_ body: String, _ args: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(Self.common + body, arguments: args, in: nil, contentWorld: .defaultClient)
    }
    private func object(_ body: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
        guard let s = try await js(body, args) as? String, let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else {
            throw Failure("Die Seite ließ sich nicht auslesen.")
        }
        return o
    }

    private static let common = #"""
    const clean = s => (s || '').replace(/\s+/g, ' ').trim();
    const abs = (u, e) => { try { return new URL(u, (e && e.baseURI) || document.baseURI).href } catch (x) { return '' } };
    const style = (e, p) => e.ownerDocument.defaultView.getComputedStyle(e, p || null);
    const shown = e => { const r = e.getBoundingClientRect(), s = style(e); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0'; };
    const nodes = [];
    const walk = root => { for (const e of root.querySelectorAll('*')) { if (nodes.length > 12000) return; nodes.push(e);
      if (e.shadowRoot) walk(e.shadowRoot);
      if (e.tagName === 'IFRAME') { try { if (e.contentDocument) walk(e.contentDocument); } catch (x) {} } } };
    walk(document);
    const pick = t => { t = (t || '').trim(); if (!t) return null;
      const n = t.replace(/[\[\] ]/g, '');
      if (/^\d+$/.test(n)) return nodes.find(e => e.getAttribute('data-oskar') === n) || null;
      try { const all = nodes.filter(e => e.matches(t)); const hit = all.find(shown) || all[0]; if (hit) return hit; } catch (x) {}
      const l = t.toLowerCase(); const hits = nodes.filter(e => clean(e.innerText || e.getAttribute('aria-label') || '').toLowerCase().includes(l));
      return hits[hits.length - 1] || null; };
    const pen = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
    const hex = c => { let m = (c || '').match(/^rgba?\((\d+), (\d+), (\d+)(?:, ([\d.]+))?\)$/), a = 1, v;
      if (m) { v = [+m[1], +m[2], +m[3]]; a = m[4] === undefined ? 1 : +m[4]; }
      else if (pen && c) { pen.canvas.width = pen.canvas.height = 1; pen.fillStyle = '#000'; pen.fillStyle = c; pen.fillRect(0, 0, 1, 1); const d = pen.getImageData(0, 0, 1, 1).data; v = [d[0], d[1], d[2]]; a = d[3] / 255; }
      else return '';
      if (a < 0.08) return ''; return '#' + v.map(x => x.toString(16).padStart(2, '0')).join('').toUpperCase() + (a < 0.99 ? ' (' + Math.round(a * 100) + ' % deckend)' : ''); };
    const sheets = () => { const out = []; const add = l => { for (const r of l) { if (r.cssRules && !r.selectorText) { if (!r.media || !r.media.mediaText || matchMedia(r.media.mediaText).matches) add(r.cssRules); } else if (r.styleSheet) { try { add(r.styleSheet.cssRules); } catch (x) {} } else out.push(r); } };
      for (const s of document.styleSheets) { try { add(s.cssRules); } catch (x) {} } return out; };

    """#

    // MARK: Bilder

    private func collect() async throws {
        // Einmal durchblättern, damit Bilder geladen werden, die erst beim Scrollen kommen. Gewartet wird hier und nicht im Skript:
        // Im Hintergrund bremst WebKit dessen Uhr auf eine Sekunde je Schritt
        if let v = try await js("return [scrollY, Math.max(innerHeight, 400), document.documentElement.scrollHeight];") as? [NSNumber], v.count == 3 {
            let top = v[0].doubleValue, step = v[1].doubleValue, end = min(v[2].doubleValue, step * 12)
            for y in stride(from: 0, to: end, by: step) + [top] {
                _ = try await web.callAsyncJavaScript("scrollTo({ top: y, behavior: 'instant' });", arguments: ["y": y], in: nil, contentWorld: .defaultClient)
                try await Task.sleep(for: .milliseconds(90))
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        let found = try await object(#"""
        nodes.forEach(e => e.removeAttribute('data-oskar-bild'));

        const best = set => { const c = (set || '').trim().split(/,\s+/).map(x => x.trim().split(/\s+/)).filter(x => x[0]); c.sort((a, b) => (parseFloat(b[1]) || 1) - (parseFloat(a[1]) || 1)); return c.length ? c[0][0] : ''; };
        const byKey = new Map(), list = [];
        const word = /logo|wappen|emblem|wortmarke|brandmark|site-brand|navbar-brand|schriftzug/i;
        const home = a => { try { const u = new URL(a.href); return u.host === location.host && u.pathname.replace(/\/(index\.\w+)?$/, '').length <= 3; } catch (x) { return false; } };
        const rate = (e, url, alt) => { let n = 0; const file = (url || '').startsWith('data:') ? '' : (url || '').split(/[?#]/)[0].split('/').pop();
          if (word.test(file)) n += 2; if (word.test(alt || '')) n += 2;
          for (let p = e, i = 0; p && p.getAttribute && i < 6; p = p.parentElement, i++) {
            if (i < 4 && word.test((p.getAttribute('class') || '') + ' ' + p.id + ' ' + (p.getAttribute('aria-label') || ''))) { n += 2; break; } }
          if (!n) { const a = e.closest && e.closest('a[href]'); if (!(a && home(a) && e.closest('header, nav, [role=banner]'))) return 0; n = 1; }
          if (e.closest && e.closest('header, nav, [role=banner], [class*=header i], [id*=header i]')) n += 3;
          const a = e.closest && e.closest('a[href]'); if (a && home(a)) n += 3; else if (a && new URL(a.href, document.baseURI).host !== location.host) n -= 2;
          if (shown(e)) n += 1; return n; };
        const place = e => { const p = e.closest && e.closest('header, nav, footer, main, article, aside'); return p ? ({ header: 'Kopf', nav: 'Menü', footer: 'Fußzeile', main: 'Inhalt', article: 'Inhalt', aside: 'Seitenleiste' })[p.tagName.toLowerCase()] : ''; };
        const add = (e, url, kind, o = {}) => { const key = url || o.svg; if (!key || /^about:/.test(url)) return;
          const r = e ? e.getBoundingClientRect() : { width: 0, height: 0 };
          const it = { url: url || '', kind, alt: clean(o.alt).slice(0, 120), w: Math.round(o.w || r.width || 0), h: Math.round(o.h || r.height || 0), svg: o.svg || '', logo: o.logo !== undefined ? o.logo : (e ? rate(e, url, o.alt) : 0), place: e ? place(e) : '', seen: !o.w && !!e, marked: false, e };
          const old = byKey.get(key); if (old) { if (it.logo > old.logo) old.logo = it.logo; if (!old.alt) old.alt = it.alt; return; }
          byKey.set(key, it); list.push(it); };
        // Kopie mit festgeschriebenen Farben, damit das SVG auch außerhalb der Seite so aussieht
        const standalone = s => { const c = s.cloneNode(true), a = [s, ...s.querySelectorAll('*')], b = [c, ...c.querySelectorAll('*')];
          a.forEach((x, i) => { const st = style(x), y = b[i]; if (!y || !y.setAttribute || /^(defs|title|desc|style|metadata|stop)$/i.test(x.tagName)) return;
            for (const p of ['fill', 'stroke', 'stroke-width', 'opacity', 'fill-rule']) { const v = st.getPropertyValue(p); if (v) y.setAttribute(p, v); }
            y.removeAttribute('class'); });
          c.querySelectorAll('script, foreignObject').forEach(x => x.remove());
          const defs = document.createElementNS('http://www.w3.org/2000/svg', 'defs');
          s.querySelectorAll('use').forEach(u => { const id = u.getAttribute('href') || u.getAttribute('xlink:href') || ''; if (id[0] !== '#' || s.querySelector('[id="' + CSS.escape(id.slice(1)) + '"]')) return; const t = document.getElementById(id.slice(1)); if (t) defs.appendChild(t.cloneNode(true)); });
          if (defs.childNodes.length) c.prepend(defs);
          const r = s.getBoundingClientRect(); if (!c.getAttribute('viewBox') && r.width) c.setAttribute('viewBox', '0 0 ' + r.width + ' ' + r.height);
          if (r.width) { c.setAttribute('width', r.width); c.setAttribute('height', r.height); } c.removeAttribute('style'); c.setAttribute('color', style(s).color);
          c.setAttribute('xmlns', 'http://www.w3.org/2000/svg'); return new XMLSerializer().serializeToString(c); };

        for (const e of nodes) { const t = e.tagName.toLowerCase();
          if (t === 'img') {
            const real = e.currentSrc || e.src || '', lazy = ['data-src', 'data-lazy-src', 'data-original', 'data-lazy', 'data-full-url', 'data-large_image'].map(k => e.getAttribute(k)).find(x => x && !/^data:/.test(x));
            let u = best(e.getAttribute('srcset') || e.getAttribute('data-srcset') || e.getAttribute('data-lazy-srcset'));
            if (u && e.closest('picture')) { const v = [...e.closest('picture').querySelectorAll('source')].find(x => x.type === 'image/svg+xml'); if (v) u = best(v.srcset); }
            if (!u) u = lazy && (!real || real.startsWith('data:') || e.naturalWidth < 5) ? lazy : real;
            if (!u && e.closest('picture')) { const v = e.closest('picture').querySelector('source[srcset]'); if (v) u = best(v.srcset); }
            const own = abs(u, e) === real;
            add(e, abs(u, e), 'Bild', { alt: e.alt || e.title || e.getAttribute('aria-label'), w: own ? e.naturalWidth : 0, h: own ? e.naturalHeight : 0 });
            const a = e.closest('a[href]'); if (a && /\.(jpe?g|png|webp|gif|svg|avif)([?#]|$)/i.test(a.href)) add(a, a.href, 'Bild in groß', { alt: e.alt, logo: 0 });
          } else if (t === 'svg' && !(e.parentElement && e.parentElement.closest('svg'))) {
            const r = e.getBoundingClientRect(); if (r.width < 8 || !shown(e)) continue;
            const s = standalone(e); if (s.length < 400000) add(e, '', r.width < 40 && r.height < 40 ? 'SVG-Symbol' : 'SVG', { svg: s, logo: r.width < 24 ? 0 : undefined, alt: e.getAttribute('aria-label') || (e.querySelector('title') || {}).textContent });
          } else if (t === 'image' && e.closest('svg')) add(e, abs(e.getAttribute('href') || e.getAttribute('xlink:href'), e), 'Bild');
          else if (t === 'canvas') { const r = e.getBoundingClientRect(); if (r.width > 40 && shown(e)) add(e, 'canvas:' + list.length, 'Zeichenfläche'); }
          else if (t === 'video') { if (e.poster) add(e, abs(e.poster, e), 'Videobild'); const v = e.currentSrc || e.src || (e.querySelector('source') || {}).src; if (v) add(e, abs(v, e), 'Video', { logo: 0 }); }
          else if (t === 'audio') { const v = e.currentSrc || e.src || (e.querySelector('source') || {}).src; if (v) add(e, abs(v, e), 'Ton', { logo: 0 }); }
          else if ((t === 'object' || t === 'embed') && /\.svg|image\//i.test((e.data || e.src || '') + e.type)) add(e, abs(e.data || e.src, e), 'Bild');
          for (const p of [null, '::before', '::after']) { const s = style(e, p); if (p && (s.content === 'none' || s.content === 'normal')) continue;
            for (const k of ['backgroundImage', 'maskImage', 'webkitMaskImage', 'content', 'listStyleImage', 'borderImageSource']) { const v = s[k]; if (!v || v.indexOf('url(') < 0) continue;
              for (const m of v.matchAll(/url\("?([^"]*?)"?\)/g)) if (m[1][0] !== '#' && !/#[\w-]+$/.test(m[1].startsWith('data:') ? '' : m[1])) add(e, m[1], 'Hintergrundbild'); } }
        }
        document.querySelectorAll('script[type="application/ld+json"]').forEach(x => { try { const see = o => { if (!o || typeof o !== 'object') return; if (o.logo) { const u = typeof o.logo === 'string' ? o.logo : o.logo.url || o.logo.contentUrl; if (typeof u === 'string') add(null, abs(u), 'Logo laut Metadaten', { logo: 4 }); } Object.values(o).forEach(see); }; see(JSON.parse(x.textContent)); } catch (e) {} });
        document.querySelectorAll('meta[property="og:image"], meta[name="twitter:image"]').forEach(m => add(null, abs(m.content), 'Vorschaubild', { logo: word.test(m.content) ? 1 : 0 }));
        document.querySelectorAll('link[rel~=icon], link[rel=apple-touch-icon], link[rel=mask-icon]').forEach(l => add(null, abs(l.getAttribute('href')), 'Seitensymbol', { logo: 0, w: parseInt(l.sizes && l.sizes.value) || 0, h: parseInt(l.sizes && l.sizes.value) || 0 }));

        // Logos zuerst, Kleinkram zuletzt, sonst Reihenfolge der Seite
        const rank = x => x.logo >= 4 ? -x.logo : x.kind === 'SVG-Symbol' || x.kind === 'Seitensymbol' || (x.w && x.w < 24) ? 2 : 1;
        const out = list.map((x, i) => [rank(x), i, x]).sort((a, b) => a[0] - b[0] || a[1] - b[1]).map(x => x[2]).slice(0, 400);
        out.forEach((x, i) => { if (x.e && !x.e.hasAttribute('data-oskar-bild')) { x.e.setAttribute('data-oskar-bild', i + 1); } x.marked = !!x.e && !(x.e.tagName === 'IMG' && !x.e.naturalWidth) && x.e.getAttribute('data-oskar-bild') === String(i + 1); delete x.e; });
        return JSON.stringify({ list: out });
        """#)
        pictures = ((found["list"] as? [[String: Any]]) ?? []).map { o in
            Picture(url: o["url"] as? String ?? "", kind: o["kind"] as? String ?? "", alt: o["alt"] as? String ?? "", place: o["place"] as? String ?? "",
                    svg: o["svg"] as? String ?? "", width: o["w"] as? Int ?? 0, height: o["h"] as? Int ?? 0, logo: o["logo"] as? Int ?? 0, marked: o["marked"] as? Bool ?? false, scaled: o["seen"] as? Bool ?? false)
        }
        source = web.url
    }

    private func label(_ p: Picture, _ n: Int) -> String {
        let address = p.url.isEmpty ? "direkt in der Seite" : p.url.hasPrefix("data:") ? "eingebettet" : p.url.hasPrefix("canvas:") ? "gezeichnet" : p.url
        return "[\(n)] \(p.logo >= 4 ? "LOGO, " : "")\(p.kind)\(p.width > 0 ? ", \(p.scaled ? "angezeigt " : "")\(p.width)×\(p.height)" : "")\(p.place.isEmpty ? "" : ", \(p.place)")\(p.alt.isEmpty ? "" : ", „\(p.alt)“") – \(address)"
    }

    func images(filter: String, part: Int) async throws -> String {
        try await collect()
        let f = filter.lowercased()
        let all = pictures.enumerated().filter { f.isEmpty || label($1, 0).lowercased().contains(f) }
        guard !all.isEmpty else { return f.isEmpty ? "Auf dieser Seite gibt es keine Bilder. Mit screenshot kannst du aufnehmen, was zu sehen ist." : "Kein Bild passt zu „\(filter)“, insgesamt sind es \(pictures.count). Ruf images ohne query auf." }
        let size = 40, start = max(0, part - 1) * size
        let lines = all.dropFirst(start).prefix(size).map { label($1, $0 + 1) }
        return "\(all.count) Bilder auf \(web.url?.host() ?? "der Seite") (Nummern für save):\n" + lines.joined(separator: "\n")
            + (all.count > start + size ? "\n[… weitere mit part: \(part + 1)]" : "")
            + "\nSpeichern mit save, target: Nummer(n) wie '1' oder '1,4', 'logo' oder 'all'."
    }

    // MARK: Stil

    func design(_ target: String) async throws -> String {
        if !target.isEmpty { return try await elementStyle(target) }
        let o = try await object(#"""
        const areas = new Map(), texts = new Map(), fonts = new Map(), lines = new Map(), grads = new Map(), radii = new Map(), shadows = new Map();
        const up = (m, k, n) => { if (k) m.set(k, (m.get(k) || 0) + n); };
        const W = innerWidth; let total = 0;
        for (const e of nodes) { if (!shown(e)) continue; const s = style(e), r = e.getBoundingClientRect(), a = Math.min(r.width, W) * r.height; total = Math.max(total, a);
          up(areas, hex(s.backgroundColor), a); if (s.backgroundImage.includes('gradient(')) up(grads, s.backgroundImage.replace(/url\([^)]*\),?\s*/g, '').slice(0, 220), a);
          const own = clean([...e.childNodes].filter(n => n.nodeType === 3).map(n => n.data).join(' ')).length;
          if (own) { up(texts, hex(s.color), own); up(fonts, s.fontFamily.split(',')[0].replace(/["']/g, '').trim() + ' | ' + s.fontWeight, own); }
          if (parseFloat(s.borderTopWidth) > 0 && s.borderTopStyle !== 'none') up(lines, hex(s.borderTopColor), 1);
          if (s.borderRadius !== '0px') up(radii, s.borderRadius, 1); if (s.boxShadow !== 'none') up(shadows, s.boxShadow, 1); }
        const top = (m, n) => [...m].sort((a, b) => b[1] - a[1]).slice(0, n);
        const rules = sheets(), faces = [], vars = [];
        for (const r of rules) { if (r instanceof CSSFontFaceRule) { const u = [...r.style.getPropertyValue('src').matchAll(/url\("?([^")]+)"?\)/g)].map(x => x[1]); const f = u.find(x => /woff2/.test(x)) || u[0];
              if (f) { let base = (r.parentStyleSheet && r.parentStyleSheet.href) || document.baseURI; faces.push({ family: r.style.getPropertyValue('font-family').replace(/["']/g, ''), weight: r.style.getPropertyValue('font-weight') || '400', style: r.style.getPropertyValue('font-style') || 'normal', url: f.startsWith('data:') ? 'eingebettet' : new URL(f, base).href, range: r.style.getPropertyValue('unicode-range') }); } }
          else if (r.selectorText && /(^|,)\s*(:root|html|body)\b/.test(r.selectorText)) for (const p of r.style) if (p.startsWith('--')) vars.push(p); }
        const root = style(document.documentElement), body = style(document.body);
        const used = new Set([...fonts.keys()].map(k => k.split(' | ')[0].toLowerCase()));
        const values = [...new Set(vars)].map(p => [p, clean(root.getPropertyValue(p) || body.getPropertyValue(p)).slice(0, 90)]).filter(x => x[1]);
        const own = values.filter(x => !/^--wp-(admin|block|bound|editor)|^--wp--(preset--(color--(black|white|pale|vivid|cyan|light|luminous)|gradient|shadow|spacing|aspect|font-size|duotone)|style)/.test(x[0])); values.length = 0; values.push(...own);
        values.sort((a, b) => /#|rgb|hsl|color|font/i.test(b.join()) - /#|rgb|hsl|color|font/i.test(a.join()));
        const seen = new Set(), samples = [];
        for (const sel of ['body', 'header', 'nav a', 'h1', 'h2', 'h3', 'p', 'main a, article a', 'button, .button, .btn, [role=button], input[type=submit]', 'footer']) { const e = nodes.find(x => { try { return x.matches(sel) && shown(x) && !seen.has(x); } catch (y) { return false; } }); if (!e) continue; seen.add(e);
          const s = style(e); samples.push(sel.split(',')[0] + ': ' + [s.fontFamily.split(',')[0].replace(/["']/g, '') + ' ' + s.fontSize + '/' + s.lineHeight + ' ' + s.fontWeight, 'Text ' + hex(s.color), hex(s.backgroundColor) && 'Grund ' + hex(s.backgroundColor), s.letterSpacing !== 'normal' && 'Laufweite ' + s.letterSpacing, s.textTransform !== 'none' && s.textTransform, s.borderRadius !== '0px' && 'Radius ' + s.borderRadius, parseFloat(s.paddingTop) + parseFloat(s.paddingLeft) > 0 && 'Innenabstand ' + s.padding].filter(Boolean).join(', ')); }
        const pct = (m, n, sum) => top(m, n).map(x => x[0] + ' (' + Math.max(1, Math.round(100 * x[1] / sum)) + ' %)');
        const sum = m => [...m.values()].reduce((a, b) => a + b, 0) || 1;
        return JSON.stringify({ areas: pct(areas, 12, sum(areas)), texts: pct(texts, 8, sum(texts)), lines: top(lines, 5).map(x => x[0]), grads: top(grads, 4).map(x => x[0]), fonts: pct(fonts, 8, sum(fonts)),
          radii: top(radii, 4).map(x => x[0]), shadows: top(shadows, 3).map(x => x[0]), vars: values.slice(0, 40).map(x => x[0] + ': ' + x[1]), samples,
          faces: [...faces.filter(f => used.has(f.family.toLowerCase()) && (!f.range || /U\+0{0,3}(0-|\?\?)/i.test(f.range))).reduce((m, f) => { const k = f.family + '|' + f.style + '|' + f.url; m.set(k, [...new Set([...(m.get(k) || []), f.weight])]); return m; }, new Map())].sort((x, y) => x[0].includes('|normal|') ? (y[0].includes('|normal|') ? 0 : -1) : y[0].includes('|normal|') ? 1 : 0).slice(0, 16).map(([k, w]) => { const [a, b, u] = k.split('|'); return a + (b === 'normal' ? ' aufrecht' : ' KURSIV') + ', ' + (w.length > 1 ? 'eine Datei für alle Stärken ' : 'Stärke ') + w.join('/') + ' – ' + u; }),
          sheets: [...document.styleSheets].map(s => s.href).filter(Boolean).slice(0, 20), theme: (document.querySelector('meta[name=theme-color]') || {}).content || '' });
        """#)
        func list(_ k: String) -> [String] { (o[k] as? [String]) ?? [] }
        func line(_ t: String, _ k: String) -> String? { let l = list(k); return l.isEmpty ? nil : "\(t): " + l.joined(separator: ", ") }
        func block(_ t: String, _ k: String) -> String? { let l = list(k); return l.isEmpty ? nil : "\(t):\n" + l.map { "– " + $0 }.joined(separator: "\n") }
        let theme = o["theme"] as? String ?? ""
        return ["Gestaltung von \(web.url?.absoluteString ?? "")", line("Flächenfarben", "areas"), line("Textfarben", "texts"), line("Linienfarben", "lines"), theme.isEmpty ? nil : "Themenfarbe: \(theme)",
                block("Verläufe", "grads"), line("Schriften (Familie | Stärke)", "fonts"), block("Schriftdateien (mit save und url speicherbar)", "faces"), block("Typische Elemente", "samples"),
                line("Eckenradien", "radii"), block("Schatten", "shadows"), block("CSS-Variablen", "vars"), block("Stylesheets", "sheets"),
                "Genaue Farben eines Logos nennt save. Stil eines einzelnen Elements: style mit target (Nummer, CSS-Selektor oder Text)."].compactMap { $0 }.joined(separator: "\n")
    }

    private func elementStyle(_ target: String) async throws -> String {
        let o = try await object(#"""
        const e = pick(target); if (!e) return JSON.stringify({});
        const s = style(e), r = e.getBoundingClientRect(), skip = new Set(['none', 'normal', 'auto', '0px', 'rgba(0, 0, 0, 0)', 'static', 'visible', '0', 'start', '', '0% 0%', 'all', 'row', 'fill', '1']);
        const keys = ['display', 'position', 'color', 'background-color', 'background-image', 'background-size', 'background-position', 'font-family', 'font-size', 'font-weight', 'font-style', 'line-height', 'letter-spacing', 'text-transform', 'text-align', 'text-decoration-line', 'text-shadow', 'margin', 'padding', 'border-top', 'border-right', 'border-bottom', 'border-left', 'border-radius', 'box-shadow', 'opacity', 'filter', 'backdrop-filter', 'transform', 'transition', 'animation', 'gap', 'flex-direction', 'align-items', 'justify-content', 'grid-template-columns', 'max-width', 'object-fit', 'clip-path', 'z-index'];
        const props = (x, k) => k.map(p => [p, x.getPropertyValue(p)]).filter(v => !skip.has(v[1]) && !/^0px none/.test(v[1]) && !/^all 0s|^none 0s/.test(v[1])).map(v => v[0] + ': ' + v[1].slice(0, 300) + (/color$/.test(v[0]) && hex(v[1]) ? '  → ' + hex(v[1]) : ''));
        const rules = sheets().filter(x => { try { return x.selectorText && e.matches(x.selectorText); } catch (y) { return false; } }).map(x => x.cssText.slice(0, 600)).slice(-25);
        const pseudo = ['::before', '::after'].map(p => [p, style(e, p)]).filter(x => x[1].content !== 'none' && x[1].content !== 'normal').map(x => x[0] + ' { ' + props(x[1], ['content', ...keys]).join('; ') + ' }');
        return JSON.stringify({ tag: e.cloneNode(false).outerHTML.slice(0, 400), size: Math.round(r.width) + '×' + Math.round(r.height), props: props(s, keys), rules, pseudo });
        """#, ["target": target])
        guard let tag = o["tag"] as? String else { throw Failure("„\(target)“ gibt es auf der Seite nicht. Nimm eine Nummer aus read, einen CSS-Selektor oder sichtbaren Text.") }
        func list(_ k: String) -> String { ((o[k] as? [String]) ?? []).joined(separator: "\n") }
        return "Element: \(tag)\nGröße: \(o["size"] as? String ?? "") px\nBerechneter Stil:\n\(list("props"))"
            + (list("pseudo").isEmpty ? "" : "\nPseudo-Elemente:\n" + list("pseudo")) + (list("rules").isEmpty ? "" : "\nZutreffende CSS-Regeln:\n" + list("rules"))
    }

    // MARK: Quelltext, Links, Daten

    func html(_ target: String, query: String, part: Int) async throws -> String {
        let o = try await object(#"""
        const e = target ? pick(target) : document.documentElement; if (!e) return JSON.stringify({});
        const c = e.cloneNode(true);
        // Anmeldedaten und Sicherheitscodes der Sitzung gehen niemanden etwas an
        [c, ...c.querySelectorAll('input, meta')].forEach(x => { if (x.matches('input[type=hidden], input[type=password], meta[name*=csrf i], meta[name*=token i]')) { x.removeAttribute('value'); x.removeAttribute('content'); } });
        [c, ...c.querySelectorAll('[data-oskar-bild], [data-oskar]')].forEach(x => { x.removeAttribute('data-oskar'); x.removeAttribute('data-oskar-bild'); });
        if (short) { c.querySelectorAll('script:not([type="application/ld+json"]), style, noscript').forEach(x => { if (x.textContent.length > 200) x.textContent = '/* ' + x.textContent.length + ' Zeichen */'; }); c.querySelectorAll('svg').forEach(x => { if (x.innerHTML.length > 200) x.innerHTML = '<!-- Inhalt: images, save -->'; }); }
        return JSON.stringify({ html: c.outerHTML.replace(/\n\s*\n+/g, '\n') });
        """#, ["target": target, "short": target.isEmpty && query.isEmpty])
        guard let all = o["html"] as? String else { throw Failure("„\(target)“ gibt es auf der Seite nicht. Nimm eine Nummer aus read, einen CSS-Selektor oder sichtbaren Text.") }
        let chars = Array(all), size = 6000
        guard !query.isEmpty else {
            let start = max(0, part - 1) * size
            guard start < chars.count else { return "Der Quelltext hat nur \((chars.count - 1) / size + 1) Teile." }
            return "Quelltext\(target.isEmpty ? " (lange Skripte und Stile gekürzt; mit query durchsuchst du auch sie)" : " von \(target)"), Teil \(part) von \((chars.count - 1) / size + 1):\n"
                + String(chars[start..<min(chars.count, start + size)])
        }
        var found: [String] = [], from = all.startIndex, count = 0
        while let r = all.range(of: query, options: .caseInsensitive, range: from..<all.endIndex) {
            count += 1
            if found.count < 15 {
                let a = all.index(r.lowerBound, offsetBy: -160, limitedBy: all.startIndex) ?? all.startIndex, b = all.index(r.upperBound, offsetBy: 260, limitedBy: all.endIndex) ?? all.endIndex
                found.append("… " + all[a..<b].replacingOccurrences(of: "\n", with: " ") + " …")
                from = b
            } else { from = r.upperBound }
        }
        return found.isEmpty ? "„\(query)“ kommt im Quelltext nicht vor." : "\(count) Treffer für „\(query)“ im Quelltext:\n" + found.joined(separator: "\n\n")
    }

    func links(filter: String, part: Int) async throws -> String {
        let o = try await object(#"""
        const seen = new Set(), out = [];
        for (const e of nodes) { if (!/^(A|AREA)$/.test(e.tagName) || !e.href || /^(javascript|data):/i.test(e.href)) continue; const u = String(e.href); if (seen.has(u) || u === location.href + '#') continue; seen.add(u);
          const img = e.querySelector && e.querySelector('img'); out.push((clean(e.innerText || e.getAttribute('aria-label') || e.title || (img && img.alt)).slice(0, 100) || '(ohne Text)') + ' → ' + u); }
        return JSON.stringify({ list: out });
        """#)
        let all = ((o["list"] as? [String]) ?? []).filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
        guard !all.isEmpty else { return filter.isEmpty ? "Die Seite hat keine Links." : "Kein Link passt zu „\(filter)“." }
        let size = 70, start = max(0, part - 1) * size
        return "\(all.count) Links:\n" + all.dropFirst(start).prefix(size).joined(separator: "\n") + (all.count > start + size ? "\n[… weitere mit part: \(part + 1)]" : "")
            + "\nDateien davon speicherst du mit save und url."
    }

    func data(part: Int) async throws -> String {
        let o = try await object(#"""
        const meta = [...document.querySelectorAll('meta[name], meta[property]')].filter(m => m.content && !/csrf|token|viewport|verification/i.test(m.name + m.getAttribute('property'))).map(m => (m.getAttribute('property') || m.name) + ': ' + clean(m.content).slice(0, 300));
        const feeds = [...document.querySelectorAll('link[rel=alternate][type], link[rel=canonical]')].map(l => (l.title || l.rel) + ': ' + l.href);
        const ld = [...document.querySelectorAll('script[type="application/ld+json"]')].map(s => clean(s.textContent).slice(0, 4000));
        const tables = nodes.filter(t => t.tagName === 'TABLE' && t.rows.length > 1 && !t.querySelector('table')).slice(0, 20).map(t => { const rows = [...t.rows].map(r => '| ' + [...r.cells].map(c => clean(c.innerText || c.textContent).replace(/\|/g, '/')).join(' | ') + ' |');
          rows.splice(1, 0, '|' + '---|'.repeat(t.rows[0].cells.length)); return (t.caption ? clean(t.caption.textContent) + '\n' : '') + rows.join('\n'); });
        return JSON.stringify({ meta, feeds, ld, tables });
        """#)
        func list(_ k: String) -> [String] { (o[k] as? [String]) ?? [] }
        var out = ""
        for (t, k) in [("Tabellen", "tables"), ("Metadaten", "meta"), ("Strukturierte Daten (JSON-LD)", "ld"), ("Feeds und Adressen", "feeds")] where !list(k).isEmpty { out += "\(t):\n" + list(k).joined(separator: k == "tables" ? "\n\n" : "\n") + "\n\n" }
        guard !out.isEmpty else { return "Die Seite enthält weder Tabellen noch Metadaten." }
        let chars = Array(out), size = 7000, start = max(0, part - 1) * size
        guard start < chars.count else { return "Mehr Daten gibt es nicht." }
        return String(chars[start..<min(chars.count, start + size)]) + (chars.count > start + size ? "\n[… weiter mit part: \(part + 1)]" : "")
    }

    // MARK: Aufnehmen

    /// Aufnahme: sichtbarer Ausschnitt, ganze Seite („page“) oder ein Element.
    private func shoot(_ target: String) async throws -> CGImage {
        if ["page", "seite", "all", "alles", "ganz", "full"].contains(target.lowercased()) {
            let pdf = try await web.pdf(configuration: WKPDFConfiguration())
            guard let p = CGPDFDocument(CGDataProvider(data: pdf as CFData)!)?.page(at: 1) else { throw Failure("Die ganze Seite ließ sich nicht aufnehmen.") }
            let box = p.getBoxRect(.mediaBox), k = min(2, 14000 / max(box.height, 1), 4000 / max(box.width, 1))
            guard let c = CGContext(data: nil, width: Int(box.width * k), height: Int(box.height * k), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure("Die Seite ist zu groß für ein Bild.") }
            c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: box.width * k, height: box.height * k))
            c.scaleBy(x: k, y: k); c.translateBy(x: -box.minX, y: -box.minY); c.drawPDFPage(p)
            guard let img = c.makeImage() else { throw Failure("Die Seite ließ sich nicht aufnehmen.") }
            return img
        }
        let cfg = WKSnapshotConfiguration()
        if !target.isEmpty {
            guard let v = try await js("const e = target.startsWith('bild:') ? nodes.find(x => x.getAttribute('data-oskar-bild') === target.slice(5)) : pick(target); if (!e) return null; e.scrollIntoView({ block: 'center', behavior: 'instant' }); const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height, innerWidth];", ["target": target]) as? [NSNumber], v.count == 5 else {
                throw Failure("„\(target)“ gibt es auf der Seite nicht.")
            }
            try await Task.sleep(for: .milliseconds(250)) // neu Sichtbares erst zeichnen lassen
            let z = web.bounds.width / max(v[4].doubleValue, 1)
            let r = CGRect(x: v[0].doubleValue * z, y: v[1].doubleValue * z, width: v[2].doubleValue * z, height: v[3].doubleValue * z).intersection(web.bounds)
            guard r.width >= 2, r.height >= 2 else { throw Failure("„\(target)“ ist auf der Seite gerade nicht zu sehen.") }
            cfg.rect = r
        }
        let img = try await web.takeSnapshot(configuration: cfg)
        #if os(macOS)
        let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let cg = img.cgImage
        #endif
        guard let cg else { throw Failure("Die Aufnahme ist leer.") }
        return cg
    }

    func screenshot(_ target: String, name: String, folder: String) async throws -> String {
        let img = try await shoot(target)
        Self.show(img)
        var out = "Aufnahme von \(web.url?.absoluteString ?? "der Seite"): \(img.width)×\(img.height) px."
        #if os(macOS)
        if !name.isEmpty || !folder.isEmpty {
            let url = try store(Self.encode(img, .png), name: (name.isEmpty ? "Seite \(web.url?.host() ?? "")" : (name as NSString).deletingPathExtension) + ".png", folder: folder, key: nil)
            out += " Gespeichert: \(Self.path(url))."
        } else { out += " Nicht gespeichert – dafür name oder folder angeben." }
        #endif
        out += "\nFarben: " + Self.colors(img)
        let text = await Task.detached { FileReader.recognize(img) }.value
        return out + (text.isEmpty ? "" : "\nZu lesen: " + text.prefix(2500))
    }

    private static func show(_ img: CGImage) {
        let k = min(1, 1400 / Double(max(img.width, img.height))), w = max(1, Int(Double(img.width) * k)), h = max(1, Int(Double(img.height) * k))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        // Helles Logo auf Weiß wäre unsichtbar
        c.setFillColor(gray: 0.82, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        if let small = c.makeImage() { preview = (encode(small, .jpeg), w, h) }
    }

    private static func encode(_ img: CGImage, _ type: UTType) -> Data {
        let d = NSMutableData()
        guard let t = CGImageDestinationCreateWithData(d, type.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(t, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(t)
        return d as Data
    }

    private static let whiteParts = ", mit weißen Teilen"

    /// Wichtigste Farben eines Bildes mit Anteil, durchsichtige Stellen zählen nicht.
    static func colors(_ img: CGImage) -> String {
        let n = 96
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let c = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "" }
        c.interpolationQuality = .none // nicht mischen, sonst entstehen Farben, die es im Bild nicht gibt
        c.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        var bins: [Int: [Int: Int]] = [:], solid = 0, light = 0, dark = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 250 {
            let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            solid += 1
            if min(r, g, b) > 232 { light += 1 } else if max(r, g, b) < 48 { dark += 1 }
            bins[(r >> 5) << 10 | (g >> 5) << 5 | (b >> 5), default: [:]][r << 16 | g << 8 | b, default: 0] += 1
        }
        guard solid > 0 else { return "keine deckenden" }
        let top = bins.map { ($0.value.values.reduce(0, +), $0.value.max { $0.value < $1.value }!.key) }.sorted { $0.0 > $1.0 }.prefix(6).filter { $0.0 * 100 >= solid }
        return top.map { String(format: "#%06X (%d %%)", $0.1, $0.0 * 100 / solid) }.joined(separator: ", ") + (solid >= n * n * 9 / 10 ? "" : ", Grund durchsichtig"
            + (light * 100 >= solid * 6 ? whiteParts : dark * 100 >= solid * 50 ? ", überwiegend dunkel, braucht hellen Grund" : ""))
    }

    // MARK: Speichern

    #if os(macOS)
    /// Nur, was beim Öffnen nichts ausführt.
    private static let passive: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "avif", "heic", "svg", "ico", "bmp", "tiff", "tif", "pdf", "woff", "woff2", "ttf", "otf", "css", "json", "csv", "txt", "xml", "ics", "vcf", "epub",
                                               "docx", "xlsx", "pptx", "odt", "ods", "odp", "rtf", "mp4", "mov", "webm", "m4v", "mp3", "m4a", "wav", "ogg", "zip"]

    private static func path(_ u: URL) -> String { u.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }

    private func store(_ data: Data, name: String, folder: String, key: String?) throws -> URL {
        var clean = (name as NSString).lastPathComponent.replacingOccurrences(of: #"[:\\\x00-\x1f]"#, with: "-", options: .regularExpression)
        while clean.hasPrefix(".") { clean.removeFirst() }
        guard Self.passive.contains((clean as NSString).pathExtension.lowercased()) else { throw Failure("„\(clean)“ speichert OSKAR nicht, diese Dateiart kann etwas ausführen.") }
        #if DEBUG
        let dir = try FilesSelfTest.folder ?? MacFiles.target(folder, standard: "downloads")
        #else
        let dir = try MacFiles.target(folder, standard: "downloads")
        #endif
        let url = try MacFiles.free(clean, in: dir)
        try data.write(to: url, options: .withoutOverwriting)
        Self.places.withLock {
            if $0.count > 500 { $0 = [:] }
            $0[url.lastPathComponent.lowercased()] = url
            if let key, key.count < 4000 { $0[key] = url }
        }
        return url
    }

    /// `target`: Nummern aus images, „logo“, „all“ oder „page“ (ganze Seite als PDF); `address`: Datei direkt.
    func save(_ target: String, address: String, name: String, folder: String) async throws -> String {
        Self.preview = nil
        if !address.isEmpty {
            guard let u = URL(string: address, relativeTo: web.url)?.absoluteURL else { throw Failure("Ungültige Adresse.") }
            return "Gespeichert: " + (try await keep(Picture(url: u.absoluteString, kind: "Datei"), name: name, folder: folder, number: nil))
        }
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["page", "seite", "pdf"].contains(t) {
            let url = try store(try await web.pdf(configuration: WKPDFConfiguration()), name: (name.isEmpty ? (web.title ?? "Seite").prefix(80).replacingOccurrences(of: "/", with: "-") : (name as NSString).deletingPathExtension) + ".pdf", folder: folder, key: nil)
            return "Ganze Seite als PDF gespeichert: \(Self.path(url))"
        }
        // Nummern gelten nur für die Seite, auf der sie vergeben wurden
        let known = !pictures.isEmpty && source == web.url
        if !known { try await collect() }
        var wanted: [Int] = []
        if t.isEmpty || t == "logo" {
            guard let top = pictures.first, top.logo >= 2 else {
                throw Failure("Ein Logo ist auf dieser Seite nicht eindeutig zu erkennen. Sieh mit images nach und speichere die passende Nummer; meist steht es auf der Startseite oder unter Impressum und Presse.")
            }
            wanted = [0]
        } else if ["all", "alle", "alles"].contains(t) {
            wanted = pictures.indices.filter { !["SVG-Symbol", "Seitensymbol", "Video", "Ton"].contains(pictures[$0].kind) && (pictures[$0].width == 0 || pictures[$0].width >= 24) }
        } else {
            let numbers = t.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
            guard !numbers.isEmpty else { throw Failure("target muss eine Nummer aus images, 'logo', 'all' oder 'page' sein; eine Adresse gehört in url.") }
            guard known else { throw Failure("Die Nummern gelten nicht mehr, die Seite hat gewechselt. Neue Liste:\n" + (try await images(filter: "", part: 1))) }
            wanted = numbers.map { $0 - 1 }
            guard wanted.allSatisfy(pictures.indices.contains) else { throw Failure("Es gibt nur die Bilder 1 bis \(pictures.count).") }
        }
        guard !wanted.isEmpty else { throw Failure("Auf dieser Seite gibt es nichts zu speichern.") }
        let left = wanted.count - 60
        wanted = Array(wanted.prefix(60))
        let place = wanted.count > 3 && folder.isEmpty ? "downloads/Bilder \(web.url?.host() ?? "Webseite")" : folder
        var done: [String] = [], failed: [String] = []
        for i in wanted {
            try Task.checkCancellation()
            do { done.append(try await keep(pictures[i], name: wanted.count == 1 ? name : name.isEmpty ? "" : "\((name as NSString).deletingPathExtension) \(i + 1)", folder: place, number: i + 1)) }
            catch is CancellationError { throw CancellationError() }
            catch { failed.append("[\(i + 1)] \(error.localizedDescription)") }
        }
        guard !done.isEmpty else { throw Failure("Nicht gespeichert: " + failed.joined(separator: " ")) }
        if wanted.count > 1 { Self.preview = nil }
        var out = "Gespeichert:\n" + done.joined(separator: "\n")
        if !failed.isEmpty { out += "\nNicht geklappt: " + failed.joined(separator: " ") }
        if left > 0 { out += "\n\(left) weitere nicht gespeichert, nimm dafür die Nummern aus images." }
        let others = pictures.enumerated().dropFirst().filter { $1.logo >= 4 }.prefix(4).map { label($1, $0 + 1) }
        if t.isEmpty || t == "logo", !others.isEmpty { out += "\nWeitere Logos auf der Seite (falls eine andere Fassung besser passt):\n" + others.joined(separator: "\n") }
        if done.contains(where: { $0.contains("Grund durchsichtig" + Self.whiteParts) }) {
            out += "\nWICHTIG: Ein gespeichertes Bild hat weiße Teile (meist der Schriftzug) auf durchsichtigem Grund. Auf Weiß oder Hell verschwinden sie. Leg es auf eine dunkle oder kräftige Fläche, "
                + "z. B. <div style=\"background:#17252A;padding:10mm\"><img …></div>, oder nimm eine Fassung ohne weißen Schriftzug und schreib den Namen selbst daneben."
        }
        return out + "\nIn create_file setzt du Bilder mit genau diesem Pfad ein: <img src=\"Pfad\"> im HTML oder ![](Pfad) in Markdown. Nichts nachzeichnen."
    }

    /// Eine Datei holen, prüfen, ablegen und beschreiben.
    private func keep(_ p: Picture, name: String, folder: String, number: Int?) async throws -> String {
        var data = Data(), file = "", note = ""
        do {
            if !p.svg.isEmpty { data = Data(p.svg.utf8); file = (p.logo >= 2 ? "Logo" : p.alt.isEmpty ? "Grafik" : String(p.alt.prefix(40))) + ".svg" }
            else if p.url.hasPrefix("canvas:") { throw Failure("") }
            else { (data, file) = try await fetch(p.url) }
        } catch let e {
            try Task.checkCancellation()
            // Server rückt die Datei nicht heraus: abnehmen, was in der Seite zu sehen ist
            guard p.marked, let number, !["Video", "Ton"].contains(p.kind), let img = try? await shoot("bild:\(number)") else { throw e }
            data = Self.encode(img, .png); file = (p.alt.isEmpty ? "Bild \(number)" : String(p.alt.prefix(40))) + ".png"
            note = ", von der Seite abfotografiert, weil die Datei selbst nicht zu laden war\(e.localizedDescription.isEmpty ? "" : ": \(e.localizedDescription)")"
        }
        let ext = Self.kind(data) ?? (file as NSString).pathExtension.lowercased()
        let stem = ((name.isEmpty ? file : name) as NSString)
        let base = Self.passive.contains(stem.pathExtension.lowercased()) ? stem.deletingPathExtension : stem as String
        if !ext.isEmpty, !Self.passive.contains(ext) { throw Failure("„\(file)“ speichert OSKAR nicht: \(ext == "html" ? "Unter der Adresse liegt eine Webseite, keine Datei." : "Diese Dateiart kann etwas ausführen.")") }
        let full = (base.isEmpty ? "Datei" : base.replacingOccurrences(of: "/", with: "-")) + (ext.isEmpty ? "" : "." + ext)
        let url = try store(data, name: full, folder: folder, key: p.url.isEmpty || p.url.hasPrefix("canvas:") ? nil : p.url)
        var facts = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        if let img = Self.decode(data, ext: ext) {
            facts = (ext == "svg" ? "Vektorgrafik, beliebig vergrößerbar" : "\(img.width)×\(img.height) px") + ", \(facts), Farben: \(Self.colors(img))"
            Self.show(img)
        }
        return "\(number.map { "[\($0)] " } ?? "")\(Self.path(url)) (\(facts)\(note))"
    }

    private func fetch(_ address: String) async throws -> (Data, String) {
        guard let u = URL(string: address) else { throw Failure("Ungültige Adresse.") }
        switch u.scheme?.lowercased() {
        case "data":
            guard let d = try? Data(contentsOf: u), !d.isEmpty else { throw Failure("Das eingebettete Bild ist unlesbar.") }
            let mime = address.dropFirst(5).prefix { $0 != ";" && $0 != "," }
            return (d, "Bild." + (UTType(mimeType: String(mime))?.preferredFilenameExtension ?? "png"))
        case "blob":
            let s = try await web.callAsyncJavaScript("const b = await (await fetch(u)).blob(); return await new Promise(r => { const f = new FileReader(); f.onload = () => r(f.result); f.readAsDataURL(b); });", arguments: ["u": address], in: nil, contentWorld: .page) as? String
            guard let s, s.hasPrefix("data:") else { throw Failure("Das Bild ließ sich nicht laden.") }
            return try await fetch(s)
        case "http", "https":
            var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30) // sonst fragt WebKit bei bekannten Bildern nur nach Änderungen und bekommt eine leere Antwort
            // Manche Server geben Bilder nur an die eigene Seite heraus. Nur die Herkunft nennen, wie ein Browser
            if let h = web.url, h.scheme == "https" || u.scheme == "http", let host = h.host() { r.setValue("\(h.scheme!)://\(host)/", forHTTPHeaderField: "Referer") }
            let d = DocumentFetch()
            d.start(web, r)
            let got = try await d.take()
            guard !got.0.isEmpty else { throw Failure("Die Datei kam leer an.") }
            return got
        default: throw Failure("Diese Adresse lässt sich nicht laden.")
        }
    }

    /// Wahre Dateiart aus dem Inhalt – Endungen und Serverangaben stimmen oft nicht.
    private static func kind(_ d: Data) -> String? {
        let h = [UInt8](d.prefix(12)), text = String(decoding: d.prefix(600), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func at(_ i: Int, _ s: String) -> Bool { h.count >= i + s.utf8.count && Array(h[i..<(i + s.utf8.count)]) == Array(s.utf8) }
        if h.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if h.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if at(0, "GIF8") { return "gif" }
        if at(0, "RIFF"), at(8, "WEBP") { return "webp" }
        if at(4, "ftypavif") { return "avif" }
        if at(0, "%PDF") { return "pdf" }
        if at(0, "wOF2") { return "woff2" }
        if at(0, "wOFF") { return "woff" }
        if text.hasPrefix("<!doctype html") || text.hasPrefix("<html") { return "html" } // Fehlerseite statt Datei → store lehnt ab
        if text.hasPrefix("<svg") || (text.hasPrefix("<?xml") || text.hasPrefix("<!")) && text.contains("<svg") { return "svg" }
        return nil
    }

    private static func decode(_ d: Data, ext: String) -> CGImage? {
        if ext == "svg" {
            guard let i = NSImage(data: d), i.size.width > 0 else { return nil }
            let k = 800 / max(i.size.width, i.size.height)
            var r = CGRect(x: 0, y: 0, width: i.size.width * k, height: i.size.height * k)
            return i.cgImage(forProposedRect: &r, context: nil, hints: nil)
        }
        guard ["png", "jpg", "jpeg", "gif", "webp", "avif", "heic", "ico", "bmp", "tiff", "tif"].contains(ext), let s = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }
    #endif
}
