import XCTest

/// OSKARs Hand auf dem iPhone: ein UI-Test, der nichts testet, sondern Aufträge vom Mac ausführt (tippen, wischen,
/// schreiben, lesen, Bild). Nur so erlaubt iOS, andere Apps zu bedienen.
///
/// Sicherheit: Der Dienst lauscht nur im verschlüsselten Entwickler-Tunnel zwischen iPhone und gekoppeltem Mac (Kabel oder WLAN),
/// und jede Verbindung muss zuerst das Einmal-Kennwort dieses Starts nennen – auch andere Apps auf dem iPhone bleiben draußen.
final class Hand: XCTestCase {
    private var app: XCUIApplication?
    private var appID = ""
    private lazy var springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testServe() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        guard let token = env["HAND_TOKEN"], token.count >= 32, let port = env["HAND_PORT"].flatMap(UInt16.init), let host = env["HAND_HOST"] else {
            throw XCTSkip("Wird nur von OSKAR gestartet.")
        }
        Self.dontWaitForIdle()
        let server = try HandServer(host: host, port: port, token: token)
        server.start()
        // Ohne Lebenszeichen vom Mac von selbst aufhören, damit das iPhone nicht fernbedienbar bleibt
        while !server.stopped, Date().timeIntervalSince(server.lastContact) < 60 {
            guard let job = server.next(wait: 0.02) else {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
                continue
            }
            job.reply(autoreleasepool { perform(job.request) })
        }
        server.close()
    }

    /// Apples Testwerkzeug wartet vor und nach jedem Schritt, bis die App „ruht“ – Karten, Videos und Animationen tun das nie
    /// (gemessen: 48 s). Diese Pausen abschalten; ob der Bildschirm fertig ist, prüft `settled` selbst.
    private static func dontWaitForIdle() {
        guard let c = NSClassFromString("XCUIApplicationProcess") else { return }
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["shouldSkipPreEventQuiescence", "shouldSkipPostEventQuiescence", "shouldSkipSpindumpInQuiescence"] {
            if let m = class_getInstanceMethod(c, NSSelectorFromString(name)) { method_setImplementation(m, imp_implementationWithBlock(yes)) }
        }
        let nothing: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        if let m = class_getInstanceMethod(c, NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")) {
            method_setImplementation(m, imp_implementationWithBlock(nothing))
        }
    }

    /// Bildschirm lesen, sobald er zweimal hintereinander gleich aussieht (höchstens `limit` Sekunden).
    private func settled(_ limit: Double) -> [[String: Any]]? {
        func look() -> [[String: Any]]? {
            guard let s = try? front?.snapshot() else { return nil }
            var out: [[String: Any]] = []
            collect(s, screen: springboard.frame, keys: Self.keyboard(s), into: &out)
            return out
        }
        func mark(_ l: [[String: Any]]?) -> String {
            (l ?? []).map { "\($0["kind"] ?? "")\($0["name"] ?? "")\($0["value"] ?? "")\($0["focus"] ?? "")\(Int(($0["y"] as? CGFloat ?? 0) / 4))" }.joined(separator: "|")
        }
        let end = Date().addingTimeInterval(limit)
        var last = look()
        while Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            let now = look()
            if now != nil, mark(now) == mark(last) { return now }
            last = now
        }
        return last ?? look()
    }

    private static func keyboard(_ s: XCUIElementSnapshot) -> CGRect? {
        if s.elementType == .keyboard { return s.frame.height > 60 ? s.frame : nil }
        for c in s.children { if let k = keyboard(c) { return k } }
        return nil
    }

    /// Tastaturfokus direkt aus dem gelesenen Bild; `hasFocus` meint nur Tab-Bedienung.
    private static func typingHere(_ s: XCUIElementSnapshot) -> Bool {
        let o = s as AnyObject
        guard o.responds(to: NSSelectorFromString("hasKeyboardFocus")) else { return s.hasFocus }
        return (o.value(forKey: "hasKeyboardFocus") as? Bool) ?? s.hasFocus
    }

    private func focused(_ s: XCUIElementSnapshot) -> XCUIElementSnapshot? {
        for c in s.children { if let f = focused(c) { return f } }
        return Self.typingHere(s) && Self.fields.contains(s.elementType) ? s : nil
    }
    private static let fields: Set<XCUIElement.ElementType> = [.textField, .secureTextField, .textView, .searchField, .comboBox, .webView, .other]

    private func perform(_ r: [String: Any]) -> [String: Any] {
        func num(_ k: String) -> Double { (r[k] as? NSNumber)?.doubleValue ?? .nan }
        func point(_ x: String, _ y: String) -> XCUICoordinate? {
            let p = CGVector(dx: num(x), dy: num(y)), size = springboard.frame.size
            guard p.dx.isFinite, p.dy.isFinite, p.dx >= 0, p.dy >= 0, p.dx <= size.width, p.dy <= size.height else { return nil }
            return springboard.coordinate(withNormalizedOffset: .zero).withOffset(p)
        }
        let action = r["do"] as? String ?? ""
        if ["tap", "swipe", "type", "return"].contains(action) {
            // Systemfragen („Zugriff erlauben?“) beantwortet nur der Mensch
            guard !springboard.alerts.firstMatch.exists else { return fail("Auf dem iPhone ist ein Systemhinweis offen – den entscheidest du selbst") }
            // Der Nutzer hat inzwischen selbst etwas anderes geöffnet → nichts anfassen
            if let want = r["app"] as? String, want != frontID { return fail("Auf dem iPhone ist inzwischen eine andere App vorn") }
        }
        switch action {
        case "hello":
            let s = springboard.frame.size
            return ["ok": true, "width": s.width, "height": s.height, "ios": UIDevice.current.systemVersion]
        case "open":
            guard let id = r["app"] as? String else { return fail("App fehlt") }
            let a = XCUIApplication(bundleIdentifier: id)
            a.activate()
            guard a.wait(for: .runningForeground, timeout: 8) else { return fail("App kam nicht nach vorn") }
            app = a; appID = id
            return ["ok": true]
        case "home":
            XCUIDevice.shared.press(.home); app = nil; appID = ""
            return ["ok": true]
        case "tap":
            guard let c = point("x", "y") else { return fail("Punkt liegt nicht auf dem Bildschirm") }
            let hold = num("hold")
            if hold.isFinite, hold > 0 { c.press(forDuration: min(hold, 5)) } else { c.tap() }
            return ["ok": true]
        case "swipe":
            guard let a = point("x", "y"), let b = point("x2", "y2") else { return fail("Punkt liegt nicht auf dem Bildschirm") }
            a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .fast, thenHoldForDuration: 0)
            return ["ok": true]
        case "type":
            guard let text = r["text"] as? String, !text.isEmpty, text.count <= 2000 else { return fail("Text fehlt oder ist zu lang") }
            guard let front else { return fail("Keine App offen") }
            guard let s = try? front.snapshot(), let focus = focused(s) else { return fail("Kein Eingabefeld aktiv") }
            // Kennwörter tippt nur der Mensch
            guard focus.elementType != .secureTextField else { return fail("Kennwortfeld – das füllst du selbst aus") }
            // Altes im einzeiligen Feld ersetzen statt anhängen
            let old = focus.value as? String ?? ""
            if r["clear"] as? Bool == true, !old.isEmpty, old != focus.placeholderValue, old != focus.label { front.typeKey("a", modifierFlags: .command) }
            front.typeText(text)
            return ["ok": true]
        case "return":
            guard let front, let s = try? front.snapshot(), let focus = focused(s) else { return fail("Kein Eingabefeld aktiv") }
            guard focus.elementType != .secureTextField else { return fail("Kennwortfeld – das füllst du selbst aus") }
            front.typeText("\n")
            return ["ok": true]
        case "tree":
            let wait = num("settle")
            guard let out = settled(wait.isFinite ? min(max(wait, 0), 5) : 0) else { return fail("Bildschirm nicht lesbar") }
            return ["ok": true, "app": frontID, "items": out]
        case "shot":
            let image = XCUIScreen.main.screenshot().image
            let k = min(1, 900 / max(image.size.height, 1)), size = CGSize(width: image.size.width * k, height: image.size.height * k)
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
            let small = UIGraphicsImageRenderer(size: size, format: f).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let d = small.jpegData(compressionQuality: 0.6) else { return fail("Kein Bild") }
            return ["ok": true, "jpeg": d.base64EncodedString()]
        default: return fail("Unbekannter Auftrag")
        }
    }

    private var frontID: String { app?.state == .runningForeground ? appID : "com.apple.springboard" }

    /// Die geöffnete App; ist sie nicht mehr vorn, der Home-Bildschirm.
    private var front: XCUIApplication? {
        if let app, app.state == .runningForeground { return app }
        return springboard
    }

    private func fail(_ m: String) -> [String: Any] { ["ok": false, "error": m] }

    /// Nur, was man sehen und benennen kann.
    private func collect(_ s: XCUIElementSnapshot, screen: CGRect, keys: CGRect?, keyboard: Bool = false, into out: inout [[String: Any]]) {
        guard out.count < 250 else { return }
        let f = s.frame, secure = s.elementType == .secureTextField
        let value = secure ? "" : (s.value as? String ?? "")
        let shown = [s.label, s.title, s.placeholderValue ?? ""].first { !$0.isEmpty }
        let name = shown ?? s.identifier
        // Nur der sichtbare Teil zählt – sonst landet ein Tipp unter der Tastatur oder am Rand
        var seen = f.intersection(screen)
        // Bildschirmtastatur: Buchstaben braucht niemand, „Senden“ oder „Return“ schon
        let inKeys = keyboard || s.elementType == .keyboard
        var kind = inKeys && s.elementType != .button ? nil : Self.kinds[s.elementType]
        // Alles Übrige, was einen Namen hat und nichts mehr enthält
        if kind == nil, !inKeys, s.children.isEmpty, !s.label.isEmpty { kind = "Element" }
        if let keys, !inKeys, seen.maxY > keys.minY { seen.size.height = max(0, keys.minY - seen.minY) }
        if let kind, seen.width >= 4, seen.height >= 4, !(name.isEmpty && value.isEmpty && !["Feld", "Textfeld"].contains(kind)) {
            out.append(["kind": kind, "name": String(name.prefix(160)), "value": String(value.prefix(400)), "on": s.isEnabled,
                        "focus": Self.fields.contains(s.elementType) && Self.typingHere(s), "code": shown == nil, "keys": inKeys,
                        "x": seen.midX, "y": seen.midY, "w": seen.width, "h": seen.height])
        }
        for c in s.children { collect(c, screen: screen, keys: keys, keyboard: inKeys, into: &out) }
    }

    private static let kinds: [XCUIElement.ElementType: String] = [
        .button: "Taste", .key: "Taste", .staticText: "Text", .textField: "Feld", .secureTextField: "Kennwort", .textView: "Textfeld", .searchField: "Suchfeld",
        .cell: "Zeile", .switch: "Schalter", .link: "Link", .tab: "Tab", .icon: "App", .image: "Bild", .alert: "Hinweis", .sheet: "Blatt",
        .menuItem: "Menü", .slider: "Regler", .segmentedControl: "Auswahl", .navigationBar: "Leiste",
    ]
}
