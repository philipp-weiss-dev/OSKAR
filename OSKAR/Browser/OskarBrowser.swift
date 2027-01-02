import Foundation
import Observation
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// OSKARs eigener Browser. Läuft unsichtbar im Hintergrund; über den Globus oben kann man zusehen,
/// sich anmelden oder selbst eingreifen. Anmeldungen bleiben gespeichert (eigener Website-Speicher).
/// Kritische Klicks (Kaufen, Bezahlen, Absenden …) fragt die App immer erst beim Nutzer nach.
@Observable
@MainActor
final class OskarBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = OskarBrowser()

    let webView: WKWebView
    private(set) var title = ""
    private(set) var url: URL?
    private(set) var isLoading = false
    /// Wurde in dieser Sitzung schon etwas geladen? (Dann zeigt die Oberfläche den Globus.)
    private(set) var used = false
    /// Möchte der Nutzer zusehen? (Browser-Ansicht geöffnet)
    var showSheet = false

    private var loadContinuations: [CheckedContinuation<Void, Never>] = []
    /// Bilder, Stile, Quelltext und Daten der offenen Seite.
    @ObservationIgnored private lazy var extract = PageExtract(webView)

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        #if os(iOS)
        cfg.allowsInlineMediaPlayback = true
        #endif
        webView = WKWebView(frame: CGRect(origin: .zero, size: Self.screenSize), configuration: cfg)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if os(iOS)
        // iPhone: mobile Seiten; iPad: wie Safari auf dem iPad die Desktop-Ansicht (passt zum breiten Bildschirm)
        webView.customUserAgent = UIDevice.current.userInterfaceIdiom == .pad
            ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            : "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        #else
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        #endif
    }

    /// Größe des Bildschirms in Punkten – der Browser rendert Seiten im selben Seitenverhältnis.
    static var screenSize: CGSize {
        #if os(iOS)
        let windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return windowScene?.screen.bounds.size ?? CGSize(width: 390, height: 844)
        #else
        return NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        #endif
    }

    // MARK: Werkzeug-Einstieg

    /// Führt eine Browser-Aktion aus und liefert eine kurze Beschreibung des Ergebnisses (für das Modell).
    func run(action: String, url: String?, query: String?, target: String?, text: String?, submit: Bool, part: Int? = nil,
             name: String? = nil, folder: String? = nil) async -> String {
        PageExtract.preview = nil
        switch action.lowercased() {
        case "search":
            guard let q = query ?? text, !q.isEmpty else { return "Fehler: Suchbegriff fehlt." }
            var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
            c.queryItems = [.init(name: "q", value: q)]
            await load(c.url!)
            return await describe(maxText: 2500, maxElements: 25)
        case "open":
            guard var s = url ?? query, !s.isEmpty else { return "Fehler: URL fehlt." }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.lowercased().hasPrefix("view-source:") {
                return await run(action: "html", url: String(s.dropFirst(12)), query: nil, target: nil, text: nil, submit: false, part: part)
            }
            if !s.contains("://") { s = "https://" + s }
            guard let u = URL(string: s) else { return "Fehler: Ungültige URL." }
            await load(u)
            return await describe(maxText: 3000, maxElements: 40)
        case "read":
            guard used else { return "Fehler: Es ist noch keine Seite offen. Erst 'open' oder 'search'." }
            return await describe(maxText: 6000, maxElements: 60, part: part ?? 1)
        case "images", "save", "style", "html", "links", "data", "screenshot":
            return await pull(action.lowercased(), url: url ?? "", query: query ?? "", target: target ?? "", part: max(1, part ?? 1), name: name ?? "", folder: folder ?? "")
        case "click":
            return await click(target ?? text ?? "")
        case "type":
            return await type(target ?? "", text: text ?? "", submit: submit)
        case "back":
            guard webView.canGoBack else { return "Fehler: Keine vorherige Seite." }
            #if os(macOS)
            if let f = stageFrame { SwarmOverlay.shared.swipe(from: CGPoint(x: f.minX + f.width * 0.35, y: f.midY), to: CGPoint(x: f.minX + f.width * 0.6, y: f.midY)) }
            #endif
            webView.goBack()
            await waitForLoad()
            return await describe(maxText: 2000, maxElements: 30)
        case "show":
            keepOpen()
            return "Browser für den Nutzer geöffnet."
        default:
            return "Fehler: Unbekannte Aktion „\(action)“."
        }
    }

    /// Auslesen, was über den Text hinausgeht. Mit `url` wird die Seite vorher geöffnet – außer bei save, dort ist es die Datei.
    private func pull(_ action: String, url: String, query: String, target: String, part: Int, name: String, folder: String) async -> String {
        if !url.isEmpty, action != "save" {
            guard let u = URL(string: url.contains("://") ? url : "https://" + url), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return "Fehler: Ungültige URL." }
            if u != webView.url { await load(u) }
            if let e = lastLoadError { lastLoadError = nil; return "Fehler: Seite konnte nicht geladen werden (\(e))." }
        }
        guard used || (action == "save" && url.contains("://")) else { return "Fehler: Es ist noch keine Seite offen. Gib url an oder nimm erst 'open'." }
        do {
            switch action {
            case "images": return try await extract.images(filter: query, part: part)
            case "style": return try await extract.design(target)
            case "html": return try await extract.html(target, query: query, part: part)
            case "links": return try await extract.links(filter: query, part: part)
            case "data": return try await extract.data(part: part)
            case "screenshot": return try await extract.screenshot(target, name: name, folder: folder)
            default:
                #if os(macOS)
                return try await extract.save(target, address: url, name: name, folder: folder)
                #else
                return "Fehler: Dateien aus dem Netz speichern geht nur auf dem Mac."
                #endif
            }
        } catch { return "Fehler: \(error.localizedDescription)" }
    }

    // MARK: Laden

    func load(_ u: URL) async {
        used = true
        webView.load(URLRequest(url: u, timeoutInterval: 20))
        await waitForLoad()
    }

    private func waitForLoad(timeout: Double = 15) async {
        // Bis zu 2 s warten, ob überhaupt eine Navigation beginnt (Klicks und Weiterleitungen starten verzögert)
        let before = webView.url
        for _ in 0..<13 {
            if webView.isLoading || webView.url != before { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard webView.isLoading else { try? await Task.sleep(for: .milliseconds(300)); return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loadContinuations.append(c)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                self.finishLoads()
            }
        }
        // Seiten mit Nachladen etwas Zeit geben
        try? await Task.sleep(for: .milliseconds(600))
    }

    private func finishLoads() {
        let cs = loadContinuations
        loadContinuations = []
        cs.forEach { $0.resume() }
        isLoading = webView.isLoading
        title = webView.title ?? ""
        url = webView.url
    }

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        MainActor.assumeIsolated { isLoading = true; used = true; incoming = nil; extract.forget(); document = nil; mime = nil }
    }
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.finishLoads() }
    }
    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finishLoads() }
    }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            // Wird aus der Seite ein Download, meldet WebKit das als „unterbrochen“ – kein Fehler
            if self.incoming == nil { self.lastLoadError = error.localizedDescription }
            self.finishLoads()
        }
    }
    private var lastLoadError: String?

    // MARK: Dokumente (PDF, Word, Bilder …)

    @ObservationIgnored private var mime: String?
    /// Datei, die der Browser nicht anzeigen kann und die OSKAR deshalb lädt.
    @ObservationIgnored private var incoming: DocumentFetch?
    /// Schon gelesenes Dokument der offenen Seite.
    @ObservationIgnored private var document: (name: String, content: FileReader.Content)?

    func webView(_ webView: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard r.isForMainFrame else { return decisionHandler(.allow) }
        mime = r.response.mimeType
        guard !r.canShowMIMEType else { return decisionHandler(.allow) }
        incoming = DocumentFetch()
        decisionHandler(.download)
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { incoming?.start(download) }

    /// Text des Dokuments; `source` = Adresse einer angezeigten oder eingebetteten Datei (nil: läuft schon als Download).
    private func describeDocument(_ source: URL?, part: Int) async -> String {
        do {
            if document == nil {
                let fetch: DocumentFetch
                if let incoming { fetch = incoming } else if let source {
                    fetch = DocumentFetch()
                    fetch.start(webView, URLRequest(url: source, timeoutInterval: 30))
                } else { return "Fehler: Kein Dokument offen." }
                document = try await fetch.read()
            }
            guard let d = document else { return "Fehler: Kein Dokument offen." }
            title = d.name
            return "Seite: \(d.name)\nURL: \((source ?? webView.url)?.absoluteString ?? "")\nDokument (\(d.content.kind)), direkt aus OSKARs Browser gelesen"
                + (d.content.note.isEmpty ? "" : "\nHinweis: \(d.content.note)")
                + "\nInhalt:\n" + Secrets.maskFile(FileReader.slice(d.content.text, part: part), name: d.name)
        } catch {
            incoming = nil
            return "Fehler: Das Dokument in OSKARs Browser ließ sich nicht lesen: \(error.localizedDescription) "
                + "Such nicht in anderen Browsern, Apps oder im Downloads-Ordner danach, sondern sag dem Nutzer, woran es liegt."
        }
    }

    /// Seite ohne Text (Betrachter, Bild, Zeichenfläche): lesen, was zu sehen ist.
    private func seenText() async -> String {
        guard let img = try? await webView.takeSnapshot(configuration: nil) else { return "" }
        #if os(macOS)
        let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let cg = img.cgImage
        #endif
        guard let cg else { return "" }
        return await Task.detached { FileReader.recognize(cg) }.value
    }

    /// Links mit target=_blank (neues Fenster) im selben Browser öffnen.
    nonisolated func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                             for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    // MARK: Lesen

    /// Seitentext plus nummerierte, anklickbare Elemente.
    private func describe(maxText: Int, maxElements: Int, part: Int = 1) async -> String {
        if document != nil || incoming != nil { return await describeDocument(nil, part: part) }
        if let e = lastLoadError { lastLoadError = nil; return "Fehler: Seite konnte nicht geladen werden (\(e))." }
        let kind = ((try? await webView.evaluateJavaScript("document.contentType")) as? String ?? mime ?? "").lowercased()
        if kind == "application/pdf" || kind.hasPrefix("image/") || kind.hasPrefix("audio/") || kind.hasPrefix("video/"), let u = webView.url {
            return await describeDocument(u, part: part)
        }
        let start = max(0, part - 1) * maxText
        let js = """
        (() => {
          const vis = el => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
            return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
          const label = el => (el.innerText || el.value || el.getAttribute('aria-label') || el.getAttribute('placeholder')
            || el.getAttribute('title') || el.getAttribute('name') || el.getAttribute('alt') || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
          const els = [...document.querySelectorAll('a[href], button, input:not([type=hidden]), select, textarea, [role=button], [role=link], [onclick]')]
            .filter(vis).filter(el => label(el) || ['input','select','textarea'].includes(el.tagName.toLowerCase())).slice(0, \(maxElements));
          let n = 0;
          document.querySelectorAll('[data-oskar]').forEach(e => e.removeAttribute('data-oskar'));
          const list = els.map(el => { n++; el.setAttribute('data-oskar', n);
            const tag = el.tagName.toLowerCase(); const type = (el.getAttribute('type') || '').toLowerCase();
            const kind = tag === 'a' ? 'Link' : tag === 'button' || el.getAttribute('role') === 'button' || type === 'submit' ? 'Knopf'
              : tag === 'select' ? 'Auswahl' : type === 'password' ? 'Passwortfeld' : type === 'checkbox' ? 'Häkchen' : (tag === 'input' || tag === 'textarea') ? 'Feld' : tag;
            return '[' + n + '] ' + kind + ' „' + label(el) + '“'; });
          // Hauptinhalt statt Navigation, Menüs und Fußzeile – sonst bleibt bei Nachrichtenseiten vom Textbudget kaum etwas für die Meldungen.
          const main = document.querySelector('main, [role=main], #main, #content, article');
          const root = main && main.innerText.trim().length > 600 ? main : document.body;
          // Eingebettete Rahmen gehören für den Leser zur Seite
          const frames = [...document.querySelectorAll('iframe')].filter(vis).map(f => { try { return f.contentDocument.body.innerText.trim(); } catch (e) { return ''; } }).filter(t => t);
          const all = [root ? root.innerText : '', ...frames].join('\\n\\n').replace(/\\n{3,}/g, '\\n\\n');
          const text = all.slice(\(start), \(start + maxText));
          const file = [...document.querySelectorAll('embed, object, iframe')].filter(vis)
            .filter(e => (e.type || '') === 'application/pdf' || /\\.pdf(\\?|#|$)|sendfile/i.test(e.src || e.data || '')).map(e => e.src || e.data)[0] || '';
          // Überschriften (Schlagzeilen, Abschnitte) kompakt vorneweg – sie tragen bei Übersichtsseiten die eigentliche Information.
          const seen = new Set();
          const headings = root ? [...root.querySelectorAll('h1, h2, h3')].filter(vis)
            .map(h => h.innerText.replace(/\\s+/g, ' ').trim()).filter(h => h.length >= 12 && !seen.has(h) && seen.add(h)).slice(0, 30) : [];
          return JSON.stringify({ title: document.title, url: location.href, text, list, headings, file, total: all.length, images: document.images.length });
        })()
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "Fehler: Seite ließ sich nicht lesen."
        }
        let text = (j["text"] as? String) ?? ""
        let list = (j["list"] as? [String]) ?? []
        // Seite, die nur ein eingebettetes PDF zeigt
        if text.count < 400, let f = j["file"] as? String, let u = URL(string: f), ["http", "https"].contains(u.scheme ?? "") {
            return await describeDocument(u, part: part)
        }
        title = j["title"] as? String ?? title
        var out = "Seite: \(title)\nURL: \(j["url"] as? String ?? "")\n"
        if text.lowercased().contains("captcha") || text.lowercased().contains("i'm not a robot") || text.lowercased().contains("ich bin kein roboter") {
            out += "HINWEIS: Die Seite verlangt eine Roboter-Prüfung. Bitte den Nutzer, den Browser zu öffnen (Globus oben) und sie selbst zu lösen.\n"
        }
        let headings = (j["headings"] as? [String]) ?? []
        if headings.count >= 3 { out += "Überschriften:\n" + headings.map { "– " + $0.prefix(160) }.joined(separator: "\n") + "\n" }
        out += "Inhalt:\n\(text)\n"
        if let total = j["total"] as? Int, total > start + maxText { out += "[… Seite geht weiter: read mit part: \(start / maxText + 2)]\n" }
        if part == 1, text.trimmingCharacters(in: .whitespacesAndNewlines).count < 40 {
            let seen = await seenText()
            out += seen.isEmpty ? "HINWEIS: Diese Seite enthält keinen lesbaren Text. Such den Inhalt nicht in anderen Browsern oder Apps, sondern sag dem Nutzer, dass hier nichts zu lesen ist.\n"
                : "Auf der Seite zu sehen (Texterkennung):\n\(seen.prefix(maxText))\n"
        }
        if part == 1, let n = j["images"] as? Int, n > 0 { out += "[\(n) Bilder auf der Seite: images listet sie, save speichert sie (target 'logo' für das Logo); Farben und Schriften mit style]\n" }
        if !list.isEmpty { out += "Elemente (mit click/type über die Nummer ansprechen):\n" + list.joined(separator: "\n") }
        return out
    }

    // MARK: Handeln

    private static let risky = #"(?i)(kauf|bestell|bezahl|zahlungspflichtig|checkout|zur kasse|buchen|abschicken|absenden|senden|send|submit|buy|pay|order|purchase|delete|löschen|kündig|unsubscribe|abonnier|überweis|transfer|bestätigen|confirm)"#

    private func element(_ target: String) -> String {
        // Nummer → data-oskar, sonst sichtbarer Text
        let t = target.trimmingCharacters(in: CharacterSet(charactersIn: " []"))
        if Int(t) != nil { return "document.querySelector('[data-oskar=\"\(t)\"]')" }
        let esc = t.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return """
        ([...document.querySelectorAll('a, button, [role=button], [role=link], input[type=submit], input[type=button], summary, label')]
          .find(e => ((e.innerText || e.value || e.getAttribute('aria-label') || '').trim().toLowerCase().includes('\(esc.lowercased())'))))
        """
    }

    private func click(_ target: String) async -> String {
        guard !target.isEmpty else { return "Fehler: Was soll angeklickt werden? Nummer aus 'read' angeben." }
        let probe = "(() => { const e = \(element(target)); if (!e) return null; return (e.innerText || e.value || e.getAttribute('aria-label') || '').trim().slice(0, 80); })()"
        guard let label = try? await webView.evaluateJavaScript(probe) as? String else {
            return "Fehler: Element „\(target)“ nicht gefunden. Erst 'read' ausführen und die Nummer verwenden."
        }
        if label.range(of: Self.risky, options: .regularExpression) != nil {
            let question = "OSKAR möchte im Browser auf „\(label)“ klicken (\(webView.url?.host() ?? "Webseite"))."
            guard await confirm(question) else {
                return ConfirmGate.shared.denial(question) // samt „anders …“-Wunsch
            }
        }
        #if os(macOS)
        if let r = await spot(target) {
            let c = CGPoint(x: r.midX, y: r.midY)
            try? await SwarmOverlay.shared.reach(c)
            // Während des Flugs kann die Seite umgebaut haben: Nie etwas Kritisches anklicken, das so nicht freigegeben war
            let now = (try? await webView.evaluateJavaScript(probe) as? String) ?? ""
            if now != label, now.isEmpty || now.range(of: Self.risky, options: .regularExpression) != nil {
                return "Fehler: Die Seite hat sich gerade geändert, „\(label)“ ist dort nicht mehr. Erst 'read' ausführen."
            }
            if Task.isCancelled { return "Fehler: Abgebrochen – nicht geklickt." }
            SwarmOverlay.shared.tap(at: c)
        }
        #endif
        _ = try? await webView.evaluateJavaScript("(() => { const e = \(element(target)); e.scrollIntoView({block:'center'}); e.click(); return true; })()")
        await waitForLoad(timeout: 10)
        return "Geklickt: „\(label)“.\n" + (await describe(maxText: 2500, maxElements: 35))
    }

    private func type(_ target: String, text: String, submit: Bool) async -> String {
        guard !target.isEmpty else { return "Fehler: In welches Feld? Nummer aus 'read' angeben." }
        let info = "(() => { const e = \(element(target)); if (!e) return null; return (e.getAttribute('type') || e.tagName).toLowerCase(); })()"
        guard let type = try? await webView.evaluateJavaScript(info) as? String else {
            return "Fehler: Feld „\(target)“ nicht gefunden."
        }
        if type == "password" {
            keepOpen()
            return "Passwörter gibt OSKAR nie ein. Der Browser ist jetzt offen – bitte den Nutzer, sich selbst anzumelden."
        }
        let esc = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`").replacingOccurrences(of: "$", with: "\\$")
        let js = """
        (() => { const e = \(element(target)); e.focus();
          const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, 'value');
          if (setter && setter.set && e.tagName !== 'SELECT') setter.set.call(e, `\(esc)`); else e.value = `\(esc)`;
          e.dispatchEvent(new Event('input', {bubbles: true})); e.dispatchEvent(new Event('change', {bubbles: true}));
          return e.form ? 'form' : 'noform'; })()
        """
        #if os(macOS)
        if let r = await spot(target) {
            let line = CGPoint(x: r.minX + 10, y: r.height < 60 ? r.midY : r.minY + 18)
            try? await SwarmOverlay.shared.reach(CGPoint(x: line.x, y: line.y - 16))
            if Task.isCancelled { return "Fehler: Abgebrochen – nichts eingetragen." }
            SwarmOverlay.shared.typing(at: line, room: r.width - 20, characters: text.count, seconds: 0.45)
        }
        #endif
        let hasForm = (try? await webView.evaluateJavaScript(js) as? String) == "form"
        if submit {
            let host = webView.url?.host() ?? "Webseite"
            // Suchfelder harmlos, alles andere bestätigen lassen
            let isSearch = type == "search" || target.lowercased().contains("such") || (webView.url?.absoluteString.contains("duckduckgo") ?? false)
            let question = "OSKAR möchte auf \(host) ein Formular mit „\(text)“ abschicken."
            if !isSearch, !(await confirm(question)) {
                return "Der Text steht im Feld, das Formular ist nicht abgeschickt. " + ConfirmGate.shared.denial(question)
            }
            let sub = hasForm
                ? "(() => { const e = \(element(target)); e.form.requestSubmit ? e.form.requestSubmit() : e.form.submit(); })()"
                : "(() => { const e = \(element(target)); ['keydown','keypress','keyup'].forEach(t => e.dispatchEvent(new KeyboardEvent(t, {key:'Enter', code:'Enter', keyCode:13, bubbles:true}))); })()"
            #if os(macOS)
            SwarmOverlay.shared.pulse()
            #endif
            _ = try? await webView.evaluateJavaScript(sub)
            await waitForLoad(timeout: 10)
            return "Eingetragen und abgeschickt.\n" + (await describe(maxText: 2500, maxElements: 35))
        }
        return "Eingetragen: „\(text)“."
    }

    /// Offen lassen, bis der Nutzer selbst schließt.
    private func keepOpen() {
        showSheet = true
        #if os(macOS)
        openedForSwarm = false
        #endif
    }

    #if os(macOS)
    // MARK: Bühne für den Schwarm

    static let watchKey = "browserWatch"
    /// Nur zum Zusehen aufgeklappt – klappt nach der Aufgabe wieder zu.
    @ObservationIgnored private var openedForSwarm = false

    /// Sichtbare Fläche der Seite auf dem Bildschirm (Ursprung oben links); nil, wenn sie nicht zu sehen ist.
    private var stageFrame: CGRect? {
        guard showSheet, SwarmOverlay.enabled, let w = webView.window, w.isVisible, w.occlusionState.contains(.visible) else { return nil }
        return flipped(w.convertToScreen(webView.convert(webView.visibleRect, to: nil)))
    }

    private func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: SwarmOverlay.top - r.maxY, width: r.width, height: r.height) }

    /// Browser aufklappen, wenn OSKAR vorne ist und der Nutzer zusehen möchte. Arbeitet er woanders, bleibt alles im Hintergrund.
    private func openStage() async {
        guard !showSheet, SwarmOverlay.enabled, UserDefaults.standard.object(forKey: Self.watchKey) as? Bool ?? true,
              NSApp.isActive, NSApp.windows.contains(where: { !($0 is NSPanel) && $0.canBecomeMain && $0.occlusionState.contains(.visible) }) else { return }
        openedForSwarm = true
        showSheet = true
        try? await MacUI.wait(upTo: 400) { webView.window != nil }
        try? await Task.sleep(for: .milliseconds(350)) // Aufklappen abwarten, sonst stimmen die Orte nicht
    }

    /// Element ins Bild holen und seinen Ort auf dem Bildschirm liefern. nil = nicht zu sehen, dann ohne Schwarm weiter.
    func spot(_ target: String) async -> CGRect? {
        await openStage()
        guard let stage = stageFrame else { return nil }
        let js = "(() => { const e = \(element(target)); if (!e) return null; e.scrollIntoView({block:'center', behavior:'instant'}); const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; })()"
        guard let v = try? await webView.evaluateJavaScript(js) as? [NSNumber], v.count == 4 else { return nil }
        let z = webView.pageZoom * webView.magnification
        var r = CGRect(x: v[0].doubleValue * z, y: v[1].doubleValue * z, width: v[2].doubleValue * z, height: v[3].doubleValue * z)
        if !webView.isFlipped { r.origin.y = webView.bounds.height - r.maxY }
        guard let w = webView.window else { return nil }
        let screen = w.convertToScreen(webView.convert(r, to: nil)), seen = flipped(screen).intersection(stage)
        // Liegt an der Stelle ein anderes Fenster, sähe es aus, als klickte OSKAR dort
        guard !seen.isEmpty, NSWindow.windowNumber(at: CGPoint(x: seen.midX, y: SwarmOverlay.top - seen.midY), belowWindowWithWindowNumber: 0) == w.windowNumber else { return nil }
        return seen
    }

    /// Aufgabe zu Ende: Nur zum Zusehen aufgeklappt → Ergebnis kurz stehen lassen, dann schließen.
    func leaveStage() {
        guard openedForSwarm else { return }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            // Neue Aufgabe läuft schon oder der Nutzer ist selbst in der Seite → offen lassen
            guard openedForSwarm, !SwarmOverlay.shared.isWorking, !userIsInside else { return }
            openedForSwarm = false
            showSheet = false
        }
    }

    private var userIsInside: Bool {
        guard let w = webView.window, w.isKeyWindow, let r = w.firstResponder as? NSView else { return false }
        return r.isDescendant(of: webView)
    }
    #endif

    // MARK: Rückfrage

    private func confirm(_ question: String) async -> Bool {
        await ConfirmGate.shared.ask(question, offerBrowser: true)
    }
}
