import Foundation
import Network
import WebKit

/// Die abgeschlossene Web-Ansicht, in der OSKARs Werke laufen. Der Code darin stammt von einem Sprachmodell und gilt als fremd:
/// kein Internet, keine Dateien, keine anderen Seiten, keine neuen Fenster. Nach außen führt nur die Brücke (`CreationBridge`).
/// Mehrere unabhängige Sperren, damit eine einzelne Lücke nicht reicht.
@MainActor
enum CreationLock {
    /// 1. Sperre: Die Seite selbst darf nichts laden.
    static let policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; "
        + "media-src data: blob:; connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; object-src 'none'; "
        + "form-action 'none'; base-uri 'none'; webrtc 'block'"

    /// 2. Sperre: WebKit bricht jede Netzanfrage ab, egal woher.
    private static let rules = "[" + ["https?", "wss?", "ftp", "file"].map { #"{"trigger":{"url-filter":"^\#($0)://"},"action":{"type":"block"}}"# }.joined(separator: ",") + "]"
    private static var compiled: WKContentRuleList?

    /// 4. Sperre: Direktverbindungen (WebRTC, WebTransport) gehen an den ersten drei vorbei – darum gibt es sie nicht.
    private static let strip = """
    (() => { for (const n of ['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','RTCIceTransport','WebTransport','WebSocket','EventSource','SharedWorker','Worker','open'])
      { try { Object.defineProperty(window, n, { value: undefined, writable: false, configurable: false }) } catch (e) {} }
      // Schon beim Klick auf einen Link baut WebKit eine Verbindung auf, bevor es um Erlaubnis fragt – darum kommt es nie zum Klick
      const away = e => { const l = e && e.closest && e.closest('a, area'); return l && !/^#/.test(l.getAttribute('href') || l.getAttribute('xlink:href') || '#') };
      const stop = e => { if (e.composedPath().some(away)) e.preventDefault() };
      for (const n of ['click', 'auxclick']) window.addEventListener(n, stop, true);
      window.addEventListener('submit', e => e.preventDefault(), true);
      const fix = (o, n, f) => Object.defineProperty(o, n, { value: f, writable: false, configurable: false });
      const click = HTMLElement.prototype.click, send = EventTarget.prototype.dispatchEvent;
      fix(HTMLElement.prototype, 'click', function () { if (!away(this)) click.call(this) });
      fix(EventTarget.prototype, 'dispatchEvent', function (e) { return this instanceof Element && away(this) && /click/.test(e.type) ? false : send.call(this, e) });
      fix(HTMLFormElement.prototype, 'submit', () => {}); fix(HTMLFormElement.prototype, 'requestSubmit', () => {});
    })();
    """

    /// Ohne die übersetzten Regeln gibt es keine Ansicht – lieber kein Werk als ein offenes.
    static func configuration() async throws -> WKWebViewConfiguration {
        let list: WKContentRuleList
        if let compiled { list = compiled } else {
            guard let made = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "oskar-werke-1", encodedContentRuleList: rules) else {
                throw NSError(domain: "OSKAR.Werke", code: 1, userInfo: [NSLocalizedDescriptionKey: "Die Netzsperre für Werke ließ sich nicht einrichten."])
            }
            compiled = made
            list = made
        }
        let c = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        // 3. Sperre: Alles, was trotzdem hinaus will, landet bei einem Vermittler, den es nicht gibt (auch die Namensauflösung).
        var dead = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: 9))
        dead.allowFailover = false
        store.proxyConfigurations = [dead]
        c.websiteDataStore = store
        c.userContentController.add(list)
        c.userContentController.addUserScript(WKUserScript(source: strip, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.isElementFullscreenEnabled = false
        c.defaultWebpagePreferences.allowsContentJavaScript = true
        c.mediaTypesRequiringUserActionForPlayback = []
        return c
    }

    /// Die Vorgaben müssen vor allem anderen stehen: Eine Seite kann sie danach nur noch verschärfen, nicht lockern.
    static func sealed(head: String, body: String) -> String {
        """
        <!DOCTYPE html><html lang="\(Locale.current.language.languageCode?.identifier ?? "de")"><head>
        <meta http-equiv="Content-Security-Policy" content="\(policy)"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1"><meta name="referrer" content="no-referrer">
        \(head)</head><body>\(body)</body></html>
        """
    }

    /// Nur die eigene Seite laden; Links, Weiterleitungen und Formulare führen nirgendwohin.
    static func allows(_ action: WKNavigationAction) -> Bool {
        action.navigationType == .other && action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank"
    }
}
