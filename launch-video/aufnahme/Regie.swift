import SwiftUI
import UserNotifications
#if os(macOS)
import AppKit

extension Notification.Name { static let regie = Notification.Name("regie") }

extension NSWindow {
    /// Fenster darf größer als der Bildschirm sein – so entsteht 4K auf einem kleineren Display.
    @objc func regieFrei(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
    static func regieFreigeben() {
        guard let a = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:))),
              let b = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.regieFrei(_:to:))) else { return }
        method_setImplementation(a, method_getImplementation(b))
    }
}

extension UserDefaults {
    /// Eigener Speicher für den Dreh: nichts aus dem echten Profil ist sichtbar.
    nonisolated(unsafe) static let dreh = UserDefaults(suiteName: "de.oskar.dreh")!
}

/// Ersatz für die Mitteilungszentrale: nimmt alles an, zeigt nichts.
final class StummeMitteilungen: @unchecked Sendable {
    private static let eine = StummeMitteilungen()
    static func current() -> StummeMitteilungen { eine }
    weak var delegate: (any UNUserNotificationCenterDelegate)?
    func requestAuthorization(options: UNAuthorizationOptions, completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void) { completionHandler(false, nil) }
    func add(_ r: UNNotificationRequest, withCompletionHandler: (@Sendable ((any Error)?) -> Void)? = nil) {}
    func add(_ r: UNNotificationRequest) async throws {}
    func pendingNotificationRequests() async -> [UNNotificationRequest] { [] }
    func deliveredNotifications() async -> [UNNotification] { [] }
    func removePendingNotificationRequests(withIdentifiers: [String]) {}
    func removeDeliveredNotifications(withIdentifiers: [String]) {}
    func notificationSettings() async -> UNNotificationSettings { await UNUserNotificationCenter.current().notificationSettings() }
}

/// Bedient die echte App nach einem Drehbuch: eine Anweisung je Zeile (DREH_BUCH=<Datei>). Jede Zeile wird mit Uhrzeit protokolliert.
@MainActor enum Regie {
    private static let env = ProcessInfo.processInfo.environment
    private static var fenster: NSWindow? { NSApp.windows.first { $0.isVisible && $0.frame.width > 300 && $0.sheetParent == nil } }
    /// Oberstes Blatt über dem Hauptfenster
    private static var vorderstes: NSWindow? { var w = fenster; while let s = w?.attachedSheet { w = s }; return w }
    private static var laeuft = false

    static func log(_ s: String) { print(String(format: "REGIE %.3f %@", ProcessInfo.processInfo.systemUptime, s)); fflush(stdout) }
    private static func sag(_ k: String, _ v: String = "") { NotificationCenter.default.post(name: .regie, object: (k, v)) }
    private static func warte(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func vorbereiten() {
        setbuf(stdout, nil)
        NSWindow.regieFreigeben()
        let d = UserDefaults.dreh
        for (k, v) in ["engine": "kit", "kitBaseURL": env["DREH_KIT_URL"] ?? "", "kitModel": env["DREH_KIT_MODELL"] ?? "", "voiceID": ""] where !v.isEmpty || k == "voiceID" { d.set(v, forKey: k) }
        for k in ["speakTypedReplies", "fillers", "openThreads", "noticeHabits", "selfFacts", "rewindOn", "presenceOn", "wakeWord"] { d.set(false, forKey: k) }
        d.set(true, forKey: "danceToSound")
        d.set(Double(env["DREH_SCHRIFT"] ?? "") ?? 20, forKey: "chatFontSize")
        d.set(Double(env["DREH_CHAT"] ?? "") ?? 420, forKey: "chatHeight")
        if let m = env["DREH_MERKEN"] { Prefs.facts = []; _ = Memory.remember(m) }
        if env["DREH_WECKER_LEEREN"] != nil { d.removeObject(forKey: "wakeAlarms"); AlarmStore.shared.reload() }
    }

    static func start(_ model: AppModel) {
        guard !laeuft, let pfad = env["DREH_BUCH"], let buch = try? String(contentsOfFile: pfad, encoding: .utf8) else { return }
        laeuft = true
        Task {
            await warte(1)
            for zeile in buch.split(separator: "\n").map(String.init) where !zeile.hasPrefix("#") {
                let t = zeile.split(separator: " ", maxSplits: 1).map(String.init), arg = t.count > 1 ? t[1] : ""
                log(zeile)
                switch t[0] {
                case "fenster":
                    let v = arg.split(separator: "x").compactMap { Double($0) }
                    if let w = fenster, v.count == 2 {
                        w.setFrameAutosaveName("")
                        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
                        w.setFrame(NSRect(x: 0, y: (NSScreen.main?.frame.maxY ?? 800) - v[1] - 30, width: v[0], height: v[1]), display: true)
                        log("fensternummer \(w.windowNumber) \(w.frame) x\(w.backingScaleFactor)")
                    }
                case "vorne": NSApp.activate(ignoringOtherApps: true); fenster?.makeKeyAndOrderFront(nil)
                case "tippe":
                    // Ruhiger Mensch: kleine, feste Schwankungen, nach Satzzeichen länger
                    for (i, c) in arg.enumerated() {
                        sag("taste", String(c)); log("taste \(c)")
                        await warte(0.062 + [0.0, 0.03, 0.012, 0.045, 0.02][i % 5] + (c == " " ? 0.03 : 0))
                    }
                case "warte": await warte(Double(arg) ?? 1)
                case "fertig":
                    await warte(0.5)
                    let ende = Date().addingTimeInterval(Double(arg) ?? 120)
                    while model.isBusy, Date() < ende { await warte(0.1) }
                    log("status \(model.isBusy ? "ZEIT ABGELAUFEN" : "fertig") | \(model.lines.last?.text.prefix(200) ?? "")")
                case "klick":
                    let v = arg.split(separator: " ").compactMap { Double($0) }
                    if v.count == 2, let w = vorderstes { log("klickziel \(w.frame)"); await klick(w, v[0], v[1]) }
                case "js": _ = try? await CreationStage.shared.web?.callAsyncJavaScript(arg, contentWorld: .page)
                case "bild": bild(arg)
                case "ende": log("aus"); exit(0)
                default: sag(t[0], arg)
                }
            }
        }
    }

    /// Echter Mausklick im Fenster; Koordinaten von oben links.
    private static func klick(_ w: NSWindow, _ x: Double, _ y: Double) async {
        let p = NSPoint(x: x, y: w.frame.height - y)
        for (typ, pause) in [(NSEvent.EventType.leftMouseDown, 0.08), (.leftMouseUp, 0.0)] {
            if let e = NSEvent.mouseEvent(with: typ, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
            await warte(pause)
        }
    }

    private static func bild(_ pfad: String) {
        guard let w = vorderstes, let v = w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pfad))
    }
}
#else
@MainActor enum Regie { static func vorbereiten() {}; static func start(_ m: AppModel) {} }
#endif
