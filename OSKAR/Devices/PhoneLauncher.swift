#if os(macOS)
import Foundation

/// Öffnet Apps auf dem eigenen iPhone oder iPad – Ersatz für die in der EU gesperrte iPhone-Synchronisierung.
///
/// Nutzt Apples Entwicklerwerkzeug `devicectl` aus Xcode, mit dem OSKAR auch aufs iPhone installiert wird. Es kann Apps nur
/// starten, nicht bedienen oder ansehen. Voraussetzung: Gerät ist mit diesem Mac gekoppelt, Entwicklermodus an, entsperrt und
/// per Kabel oder im selben WLAN erreichbar.
@MainActor
enum PhoneLauncher {
    enum Outcome: Equatable {
        case opened(String)
        case noTool, notReachable, several, locked, notInstalled(String), failed

        var isOpen: Bool { if case .opened = self { return true } else { return false } }

        /// Warum es nicht ging und was hilft – ein Satz für den Nutzer.
        func reason(_ device: DeviceKind) -> String {
            let it = device.label
            return switch self {
            case .opened(let app): "\(app) ist auf dem \(it) offen."
            case .noTool: "Von hier aus kann ich dort nichts öffnen, dafür fehlt Xcode auf diesem Mac."
            case .notReachable: "Ich erreiche dein \(it) gerade nicht. Es muss per Kabel verbunden oder im selben WLAN sein."
            case .several: "Mit diesem Mac sind mehrere Geräte dieser Art verbunden, ich weiß nicht, welches gemeint ist."
            case .locked: "Dein \(it) ist gesperrt. Entsperre es kurz."
            case .notInstalled(let app): "„\(app)“ finde ich auf dem \(it) nicht."
            case .failed: "Dein \(it) hat das Öffnen abgelehnt."
            }
        }
    }

    static let oskarID = "de.oskar.assistant"
    private static let tool = "/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl"
    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: tool) }

    struct Device: Equatable {
        let id: String
        let connected: Bool
        var udid = ""
        /// Adresse des Geräts im verschlüsselten Entwickler-Tunnel, solange er steht.
        var tunnel: String?
    }
    struct App: Equatable { let name: String; let id: String }

    /// OSKAR auf dem Gerät nach vorn holen; danach ist er im WLAN zu finden.
    static func openOskar(on kind: DeviceKind = .phone) async -> Outcome {
        await launch(App(name: "OSKAR", id: oskarID), on: kind)
    }

    /// Eine beliebige installierte App öffnen.
    static func open(_ name: String, on kind: DeviceKind = .phone) async -> Outcome {
        guard isAvailable else { return .noTool }
        let wanted = norm(name)
        guard !wanted.isEmpty else { return .notInstalled(name) }
        if wanted == "oskar" { return await openOskar(on: kind) }
        let device: Device
        switch await self.device(kind) { case .success(let d): device = d; case .failure(let e): return e.outcome }
        guard let json = await run(["device", "info", "apps", "--include-all-apps", "--device", device.id], timeout: 25).json else { return .notReachable }
        guard let app = pick(name, from: apps(json)) else { return .notInstalled(name) }
        return await launch(App(name: name, id: app.id), on: kind, device: device)
    }

    /// Gerät mit stehendem Tunnel, bereit zum Bedienen. Fragt nebenbei, ob es gesperrt ist.
    static func ready(_ kind: DeviceKind = .phone) async -> (device: Device?, problem: Outcome?) {
        let first: Device
        switch await device(kind) { case .success(let d): first = d; case .failure(let e): return (nil, e.outcome) }
        guard let lock = await run(["device", "info", "lockState", "--device", first.id], timeout: 15).json else { return (nil, .notReachable) }
        if lock["result"]?["passcodeRequired"]?.bool == true { return (nil, .locked) }
        guard case .success(let d) = await device(kind), d.id == first.id, d.tunnel != nil, !d.udid.isEmpty else { return (nil, .notReachable) }
        return (d, nil)
    }

    /// Kennung einer installierten App zum gesprochenen Namen.
    static func bundleID(_ name: String, on device: Device) async -> String? {
        if norm(name) == "oskar" { return oskarID }
        guard let json = await run(["device", "info", "apps", "--include-all-apps", "--device", device.id], timeout: 25).json else { return nil }
        return pick(name, from: apps(json))?.id
    }

    private struct Failure: Error { let outcome: Outcome }

    private static func device(_ kind: DeviceKind) async -> Result<Device, Failure> {
        guard isAvailable else { return .failure(Failure(outcome: .noTool)) }
        guard let json = await run(["list", "devices"], timeout: 12).json else { return .failure(Failure(outcome: .notReachable)) }
        let all = devices(json, kind: kind), near = all.filter(\.connected)
        // Eins davon ist gerade verbunden? Dann das. Sonst nur, wenn es eindeutig ist – nie ein fremdes Gerät erraten.
        if near.count == 1 { return .success(near[0]) }
        if all.count == 1 { return .success(all[0]) }
        return .failure(Failure(outcome: all.isEmpty ? .notReachable : .several))
    }

    private static func launch(_ app: App, on kind: DeviceKind, device known: Device? = nil) async -> Outcome {
        var target = known
        if target == nil { switch await device(kind) { case .success(let d): target = d; case .failure(let e): return e.outcome } }
        guard let target else { return .notReachable }
        let r = await run(["device", "process", "launch", "--device", target.id, app.id], timeout: 20)
        return r.ok ? .opened(app.name) : problem(r.text, app: app.name)
    }

    // MARK: Auswerten

    static func devices(_ json: JSON, kind: DeviceKind) -> [Device] {
        (json["result"]?["devices"]?.array ?? []).compactMap { d in
            let h = d["hardwareProperties"], c = d["connectionProperties"]
            guard h?["reality"]?.string == "physical", h?["deviceType"]?.string == kind.label, c?["pairingState"]?.string == "paired",
                  let id = d["identifier"]?.string else { return nil }
            return Device(id: id, connected: c?["tunnelState"]?.string == "connected", udid: h?["udid"]?.string ?? "", tunnel: c?["tunnelIPAddress"]?.string)
        }
    }

    static func apps(_ json: JSON) -> [App] {
        (json["result"]?["apps"]?.array ?? []).compactMap { a in
            guard let n = a["name"]?.string, let id = a["bundleIdentifier"]?.string, a["hidden"]?.bool != true else { return nil }
            return App(name: n, id: id)
        }
    }

    /// Genauer Name zuerst, sonst nur ein eindeutiger Teiltreffer.
    static func pick(_ name: String, from apps: [App]) -> App? {
        let wanted = norm(name)
        guard !wanted.isEmpty else { return nil }
        if let id = german[wanted] { return apps.first { $0.id == id } }
        if let hit = apps.first(where: { norm($0.name) == wanted }) { return hit }
        let near = apps.filter { norm($0.name).contains(wanted) }
        return wanted.count >= 3 && near.count == 1 ? near[0] : nil
    }

    static func problem(_ text: String, app: String) -> Outcome {
        let t = text.lowercased()
        if t.contains("locked") || t.contains("unlocked") { return .locked }
        if t.contains("not installed") || t.contains("applicationnotfound") || t.contains("application identifier") && t.contains("unknown") { return .notInstalled(app) }
        if t.contains("tunnel") || t.contains("not connected") || t.contains("unavailable") || t.contains("unable to locate") || t.contains("timed out")
            || t.contains("zeitüberschreitung") { return .notReachable }
        return .failed
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// `devicectl` nennt Apples Apps englisch.
    private static let german: [String: String] = [
        "notizen": "com.apple.mobilenotes", "rechner": "com.apple.calculator", "taschenrechner": "com.apple.calculator",
        "kamera": "com.apple.camera", "fotos": "com.apple.mobileslideshow", "einstellungen": "com.apple.Preferences",
        "nachrichten": "com.apple.MobileSMS", "imessage": "com.apple.MobileSMS", "karten": "com.apple.Maps", "musik": "com.apple.Music",
        "kalender": "com.apple.mobilecal", "erinnerungen": "com.apple.reminders", "uhr": "com.apple.mobiletimer", "wecker": "com.apple.mobiletimer",
        "wetter": "com.apple.weather", "telefon": "com.apple.mobilephone", "kurzbefehle": "com.apple.shortcuts", "woist": "com.apple.findmy",
        "dateien": "com.apple.DocumentsApp", "sprachmemos": "com.apple.VoiceMemos", "kontakte": "com.apple.MobileAddressBook",
    ]

    private static func run(_ args: [String], timeout: Double) async -> (ok: Bool, text: String, json: JSON?) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-device-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let r = try? await MacScript.run(tool, args + ["--json-output", file.path], timeout: timeout) else { return (false, "", nil) }
        let json = (try? Data(contentsOf: file)).flatMap { try? JSON.parse($0) }
        return (r.status == 0, r.err + r.out, r.status == 0 ? json : nil)
    }
}

/// „Synchronisiere mit dem iPhone“: OSKAR dort öffnen, Verbindung prüfen, Wartendes übergeben.
@MainActor
enum PhoneSync {
    private static var running = false

    static func isRequest(_ text: String) -> Bool {
        var t = text.lowercased().replacingOccurrences(of: #"[,.!?;:]+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        t = t.replacingOccurrences(of: #"^(?:(?:hey|ok|okay|oskar|bitte|please|kannst du|can you) )+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?: (?:bitte|please|jetzt|now|mal))+$"#, with: "", options: .regularExpression)
        let phone = #"(?:iphone|handy|telefon|smartphone|phone)"#, my = #"(?:(?:mit|with|dem|das|mein|meinem|my|the|to) )*"#
        let patterns = [
            #"(?:synchronisiere?n?|synce?|syncen|gleiche?|sync|synchronize)(?: (?:dich|alles|everything|jetzt|bitte|mal))* "# + my + phone + #"(?: (?:ab|synchronisieren|syncen))?"#,
            my + phone + #" (?:synchronisieren|syncen|abgleichen|sync)"#,
            #"(?:starte?|öffne|mach)(?: (?:die|bitte|mal))* iphone[- ]?(?:sync|synchronisierung|synchronisation|abgleich)"#,
            #"(?:öffne|starte?|open|start|launch) oskar (?:auf|on) "# + my + phone,
        ]
        return patterns.contains { t.range(of: "^(?:\($0))$", options: .regularExpression) != nil }
    }

    static func run() async -> String {
        guard !running else { return "Der Abgleich läuft schon." }
        running = true
        defer { running = false }
        guard let phone = Handoff.shared.phone else {
            let o = await PhoneLauncher.openOskar()
            guard o.isOpen else { return "Fehler: " + o.reason(.phone) }
            return Prefs.devicesOn ? "OSKAR ist auf dem iPhone offen, aber noch nicht mit diesem Mac gekoppelt. Das geht in den Einstellungen unter Geräte."
                : "OSKAR ist auf dem iPhone offen. Zum Abgleichen schalte in den Einstellungen unter Geräte „OSKAR kommt mit“ ein."
        }
        guard await Handoff.shared.reach(phone) else { return "Fehler: " + (Handoff.shared.wakeProblem ?? "OSKAR ist auf dem iPhone offen, aber im WLAN nicht zu finden. Sind beide im selben Netz?") }
        let r = await PhoneAlarms.shared.syncNow(phone)
        if r.left > 0 { return "Dein iPhone ist verbunden, aber \(r.left == 1 ? "ein Wecker wartet" : "\(r.left) Wecker warten") noch. \(r.note)".trimmingCharacters(in: .whitespaces) }
        return r.done == 0 ? "Dein iPhone ist verbunden. Es war nichts mehr zu übertragen."
            : "Dein iPhone ist verbunden, \(r.done == 1 ? "ein Wecker ist" : "\(r.done) Wecker sind") übertragen."
    }
}
#endif
