#if os(macOS)
import AppKit
import ApplicationServices
import Observation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Lernen durch Vorführen: Der Nutzer zeigt OSKAR einen Ablauf am Mac („Ich zeig dir, wie man die Zeiterfassung macht“),
/// OSKAR schaut zu und merkt sich Klicks (über die Bedienungshilfen – also *welches* Element, nicht nur wo),
/// Tastenkürzel und getippte Texte. Später macht OSKAR den Ablauf auf Zuruf nach; getippte Texte, die sich
/// ändern (Namen, Suchbegriffe, Nachrichten), werden zu Platzhaltern, die aus der Anfrage gefüllt werden.
/// Passwörter werden nie aufgezeichnet. Riskante Schritte (Senden, Löschen …) fragt OSKAR beim Nachmachen vorher ab.

struct DemoStep: Codable, Equatable {
    enum Kind: String, Codable { case app, click, type, key, secret }
    var kind: Kind
    var app = ""
    var bundle = ""
    /// Getippter Text bzw. Tastenkombination
    var text = ""
    // Klickziel
    var role = ""
    var label = ""
    var identifier = ""
    var window = ""
    /// Position relativ zum Fenster (0…1) – Rückfall, wenn das Element keinen Namen hat
    var relX = -1.0, relY = -1.0
    /// Absolute Position (Punkte, oben links) – Rückfall ohne Fenster (Menüleiste, Dock)
    var absX = 0.0, absY = 0.0
    var double = false, right = false
    /// Pause vor diesem Schritt (Sekunden)
    var delay = 0.0

    var spoken: String {
        switch kind {
        case .app: return "\(app) nach vorne holen"
        case .click:
            let what = label.isEmpty ? "eine Stelle im Fenster" : "„\(label)“"
            return (right ? "Rechtsklick auf " : double ? "Doppelklick auf " : "Klick auf ") + what + (app.isEmpty ? "" : " (\(app))")
        case .type: return "„\(text)“ tippen"
        case .key: return "\(text) drücken"
        case .secret: return "Passwort eingeben (machst du selbst)"
        }
    }
}

struct Routine: Codable, Identifiable, Equatable {
    struct Param: Codable, Equatable { var name: String; var step: Int; var example: String }
    var id = UUID()
    var name: String
    var summary = ""
    var triggers: [String] = []
    var steps: [DemoStep]
    var params: [Param] = []
    var created = Date()
    var runs = 0
}

// MARK: - Speicher

@MainActor
enum Routines {
    private static let key = "oskarRoutines"

    static var all: [Routine] {
        get {
            guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([Routine].self, from: d)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(Array(newValue.suffix(60))), forKey: key) }
    }

    static func save(_ r: Routine) {
        var list = all.filter { $0.id != r.id && norm($0.name) != norm(r.name) }
        list.append(r)
        all = list
    }

    static func delete(_ id: UUID) { all.removeAll { $0.id == id } }

    static func named(_ name: String) -> Routine? {
        let n = norm(name)
        return all.first { norm($0.name) == n } ?? all.first { norm($0.name).contains(n) || n.contains(norm($0.name)) }
    }

    /// Passt die Anfrage zu einem gelernten Ablauf? Alle wichtigen Wörter des Namens oder eines Auslösers müssen vorkommen;
    /// Fragen („Was ist die Zeiterfassung?“) zählen nicht.
    static func match(_ text: String) -> Routine? {
        let t = norm(text)
        if t.hasSuffix("?") || t.range(of: #"^(was|wie|warum|wieso|wer|wann|wo|welche[rsn]?|erklär|erzähl)\b"#, options: .regularExpression) != nil { return nil }
        if t.range(of: #"\b(vergiss|lösch|losch|entfern|zeig mir|liste)\b"#, options: .regularExpression) != nil { return nil }
        let words = stems(t)
        var best: (Routine, Int)?
        for r in all {
            for phrase in [r.name] + r.triggers {
                let need = stems(norm(phrase))
                guard !need.isEmpty, need.isSubset(of: words) else { continue }
                // Nicht zu viel drumherum – sonst ist es wohl eine andere Bitte, die nur ähnlich klingt
                guard words.count <= need.count + 7 else { continue }
                if best == nil || need.count > best!.1 { best = (r, need.count) }
            }
        }
        return best?.0
    }

    static func countRun(_ id: UUID) {
        var list = all
        if let i = list.firstIndex(where: { $0.id == id }) { list[i].runs += 1; all = list }
    }

    /// Für die Werkzeugbeschreibung des Agenten.
    static var catalog: String {
        all.map { r in
            "„\(r.name)“" + (r.summary.isEmpty ? "" : " – \(r.summary)")
                + (r.params.isEmpty ? "" : " (Werte: " + r.params.map { "\($0.name), zuletzt „\($0.example)“" }.joined(separator: "; ") + ")")
        }.joined(separator: "\n")
    }

    static func norm(_ s: String) -> String {
        s.lowercased().folding(options: [.diacriticInsensitive], locale: Locale(identifier: "de_DE"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let filler: Set<String> = ["bitte", "mach", "mache", "machen", "fuhr", "fuhre", "starte", "start", "den", "die", "das",
                                              "der", "mal", "ablauf", "noch", "jetzt", "oskar", "kannst", "du", "mir", "fur", "und", "ein", "eine"]

    /// Wortstämme (erste 5 Buchstaben) ohne Füllwörter.
    static func stems(_ s: String) -> Set<String> {
        Set(s.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !filler.contains($0) }
            .map { String($0.prefix(5)) })
    }
}

// MARK: - Zuschauen

@MainActor
@Observable
final class Demonstrator {
    static let shared = Demonstrator()

    private(set) var isRecording = false
    private(set) var steps: [DemoStep] = []
    /// Vom Nutzer genannter Name („… wie man die Zeiterfassung macht“)
    var name: String?
    /// Wird ein gelernter Ablauf gerade nachgemacht?
    private(set) var playing: String?
    @ObservationIgnored var stopPlayback = false
    /// Knöpfe im schwebenden Fenster
    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var appObserver: NSObjectProtocol?
    @ObservationIgnored private var last = Date()
    @ObservationIgnored private var copied = false
    @ObservationIgnored private var panel: NSPanel?

    private struct Ev: Sendable {
        let type: NSEvent.EventType
        let location: NSPoint
        let clickCount: Int
        let flags: NSEvent.ModifierFlags
        let keyCode: UInt16
        let chars: String?
        let plain: String?
    }

    func start(name: String?) throws {
        guard AXIsProcessTrusted() else {
            MacControl.requestPermissions(force: false)
            throw NSError(domain: "OSKAR.Demo", code: 1, userInfo: [NSLocalizedDescriptionKey: MacControl.permissionHint])
        }
        stopMonitoring()
        steps = []
        self.name = name
        copied = false
        last = Date()
        isRecording = true
        // Globale Beobachter sehen nur Ereignisse in ANDEREN Apps – Klicks in OSKAR selbst landen also nie im Ablauf.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
            let isKey = e.type == .keyDown
            let ev = Ev(type: e.type, location: NSEvent.mouseLocation, clickCount: isKey ? 0 : e.clickCount, flags: e.modifierFlags,
                        keyCode: isKey ? e.keyCode : 0, chars: isKey ? e.characters : nil, plain: isKey ? e.charactersIgnoringModifiers : nil)
            MainActor.assumeIsolated { self?.handle(ev) }
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let name = app?.localizedName ?? "", bundle = app?.bundleIdentifier ?? "", regular = app?.activationPolicy == .regular
            MainActor.assumeIsolated { self?.activated(name: name, bundle: bundle, regular: regular) }
        }
        showPanel()
    }

    /// Beendet das Zuschauen und liefert die bereinigten Schritte.
    func stop() -> [DemoStep] {
        stopMonitoring()
        isRecording = false
        hidePanel()
        return Self.cleaned(steps)
    }

    func cancel() {
        stopMonitoring()
        isRecording = false
        steps = []
        hidePanel()
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        appObserver = nil
    }

    private func append(_ s: DemoStep) {
        guard steps.count < 300 else { return }
        var s = s
        s.delay = min(Date().timeIntervalSince(last), 10)
        last = Date()
        steps.append(s)
    }

    private var ownBundle: String { Bundle.main.bundleIdentifier ?? "" }

    private func activated(name: String, bundle: String, regular: Bool) {
        guard isRecording, regular, bundle != ownBundle, !name.isEmpty else { return }
        if let l = steps.last, l.kind == .app, l.bundle == bundle { return }
        var s = DemoStep(kind: .app)
        s.app = name; s.bundle = bundle
        append(s)
    }

    private func handle(_ e: Ev) {
        guard isRecording else { return }
        switch e.type {
        case .leftMouseDown, .rightMouseDown: click(e)
        case .keyDown: key(e)
        default: break
        }
    }

    // MARK: Klicks

    private func click(_ e: Ev) {
        let h = NSScreen.screens.first?.frame.height ?? 0
        let p = CGPoint(x: e.location.x, y: h - e.location.y)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success,
              let hit else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        let app = NSRunningApplication(processIdentifier: pid)
        if app?.bundleIdentifier == ownBundle { return }
        let target = AX.actionable(hit)
        var s = DemoStep(kind: .click)
        s.app = app?.localizedName ?? ""
        s.bundle = app?.bundleIdentifier ?? ""
        s.role = AX.string(target, kAXRoleAttribute) ?? ""
        s.label = AX.label(target)
        if s.label.isEmpty { s.label = AX.label(hit) }
        s.identifier = AX.string(target, "AXIdentifier") ?? ""
        s.absX = p.x; s.absY = p.y
        if let w = AX.window(of: target), let f = AX.frame(w), f.width > 0, f.height > 0 {
            s.window = AX.string(w, kAXTitleAttribute) ?? ""
            s.relX = (p.x - f.minX) / f.width
            s.relY = (p.y - f.minY) / f.height
        }
        s.right = e.type == .rightMouseDown
        // Zweiter Klick eines Doppelklicks: den vorigen Schritt aufwerten statt einen neuen anzulegen
        if e.clickCount >= 2, var prev = steps.last, prev.kind == .click, prev.label == s.label, prev.app == s.app {
            prev.double = true
            steps[steps.count - 1] = prev
            last = Date()
            return
        }
        append(s)
    }

    // MARK: Tasten

    private static let special: [UInt16: String] = [
        36: "return", 76: "enter", 48: "tab", 53: "escape", 51: "delete", 123: "left", 124: "right", 125: "down", 126: "up",
        116: "pageup", 121: "pagedown", 115: "home", 119: "end", 49: "space",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5",
    ]

    private func key(_ e: Ev) {
        guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != ownBundle else { return }
        let appName = front.localizedName ?? ""
        // Passwortfelder: nie mitschreiben – nur festhalten, DASS hier etwas Geheimes eingegeben wird
        if AX.focusedIsSecure() {
            if steps.last?.kind != .secret {
                var s = DemoStep(kind: .secret); s.app = appName; s.bundle = front.bundleIdentifier ?? ""
                append(s)
            }
            return
        }
        let cmdCtrl = e.flags.intersection([.command, .control])
        let printable = (e.chars ?? "").unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } && !(e.chars ?? "").isEmpty
        var specialName = Self.special[e.keyCode]
        if specialName == "space", cmdCtrl.isEmpty, !e.flags.contains(.option) { specialName = nil } // normales Leerzeichen = Text

        // Rücktaste korrigiert den gerade getippten Text
        if specialName == "delete", cmdCtrl.isEmpty, var prev = steps.last, prev.kind == .type, !prev.text.isEmpty {
            prev.text.removeLast()
            if prev.text.isEmpty { steps.removeLast() } else { steps[steps.count - 1] = prev }
            last = Date()
            return
        }
        // Einfügen ohne vorheriges Kopieren im Ablauf: den eingefügten Text merken, nicht die Tastenkombination
        let plain = (e.plain ?? "").lowercased()
        if cmdCtrl == .command, plain == "c" || plain == "x" { copied = true }
        if cmdCtrl == .command, plain == "v", !copied,
           let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty, clip.count <= 2000 {
            typed(clip, app: appName, bundle: front.bundleIdentifier ?? "")
            return
        }
        // Option allein erzeugt auf deutscher Tastatur Zeichen (⌥L = @) – das ist Text, keine Tastenkombination
        if cmdCtrl.isEmpty, specialName == nil, printable {
            typed(e.chars ?? "", app: appName, bundle: front.bundleIdentifier ?? "")
            return
        }
        var parts: [String] = []
        if e.flags.contains(.command) { parts.append("cmd") }
        if e.flags.contains(.control) { parts.append("ctrl") }
        if e.flags.contains(.option) { parts.append("alt") }
        if e.flags.contains(.shift) { parts.append("shift") }
        let k = specialName ?? (plain == " " ? "space" : plain)
        guard !k.isEmpty, k.count == 1 || Self.special.values.contains(k) else { return }
        var s = DemoStep(kind: .key)
        s.app = appName; s.bundle = front.bundleIdentifier ?? ""
        s.text = (parts + [k]).joined(separator: "+")
        append(s)
    }

    private func typed(_ text: String, app: String, bundle: String) {
        if var prev = steps.last, prev.kind == .type, prev.bundle == bundle {
            prev.text += text
            steps[steps.count - 1] = prev
            last = Date()
        } else {
            var s = DemoStep(kind: .type)
            s.app = app; s.bundle = bundle; s.text = text
            append(s)
        }
    }

    /// Aufräumen: Rückweg zu OSKAR (Dock-Klick auf OSKAR, ⌘⇥ am Ende) und leere Texte entfernen,
    /// doppelte „App nach vorne“-Schritte zusammenfassen.
    static func cleaned(_ steps: [DemoStep]) -> [DemoStep] {
        let own = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "OSKAR"
        var out = steps.filter { s in
            if s.kind == .click, Routines.norm(s.label) == Routines.norm(own) { return false }
            if s.kind == .type, s.text.isEmpty { return false }
            return true
        }
        while let l = out.last, l.kind == .key, l.text == "cmd+tab" || l.text == "cmd+shift+tab" { out.removeLast() }
        while let l = out.last, l.kind == .app { out.removeLast() }
        var merged: [DemoStep] = []
        for s in out {
            if s.kind == .app, let p = merged.last, p.kind == .app { merged[merged.count - 1] = s; continue }
            merged.append(s)
        }
        return merged
    }

    // MARK: Schwebendes Fenster („OSKAR schaut zu · Fertig“)

    private func showPanel() {
        hidePanel()
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 46),
                        styleMask: [.nonactivatingPanel, .borderless, .utilityWindow], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.contentView = NSHostingView(rootView: DemoPanelView())
        if let screen = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: screen.midX - 165, y: screen.maxY - 64))
        }
        p.orderFrontRegardless()
        panel = p
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        panel = nil
    }

    func markPlaying(_ name: String?) { playing = name }
}

private struct DemoPanelView: View {
    @State private var demo = Demonstrator.shared

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(.red).frame(width: 9, height: 9)
            Text("OSKAR schaut zu · \(demo.steps.count) \(demo.steps.count == 1 ? "Schritt" : "Schritte")")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            Spacer(minLength: 4)
            Button("Fertig") { demo.onFinish?() }
                .buttonStyle(.borderedProminent).controlSize(.small)
            Button { demo.onCancel?() } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).help("Abbrechen")
        }
        .padding(.horizontal, 14)
        .frame(width: 330, height: 46)
        .background(.black.opacity(0.82), in: Capsule())
    }
}

// MARK: - Verallgemeinern (Name, Auslöser, Platzhalter)

@MainActor
enum DemoLearner {
    /// Macht aus den Schritten einen benannten Ablauf. Ohne Modell: Name vom Nutzer, keine Platzhalter.
    static func generalize(_ steps: [DemoStep], name: String?) async -> Routine {
        let fallbackName = name?.trimmingCharacters(in: .whitespaces).nonEmpty ?? "Ablauf \(Routines.all.count + 1)"
        var routine = Routine(name: fallbackName, triggers: [fallbackName], steps: steps)
        let list = steps.enumerated().map { "\($0.offset + 1). \($0.element.spoken)" }.joined(separator: "\n")
        let prompt = """
        Der Nutzer hat einem Assistenten am Mac einen Ablauf vorgeführt. Die Schritte:
        \(list)
        \(name.map { "Der Nutzer nennt den Ablauf: „\($0)“." } ?? "Der Nutzer hat keinen Namen genannt.")

        Antworte NUR mit JSON in genau dieser Form:
        {"name": "kurzer Name, 2–4 Wörter, Deutsch", "summary": "ein Satz, was der Ablauf erreicht", \
        "triggers": ["3 kurze Sätze, mit denen der Nutzer ihn starten würde"], \
        "params": [{"step": Nummer eines Tipp-Schritts, "name": "was der Text ist, z. B. Empfänger, Suchbegriff, Nachricht"}]}
        Parameter NUR für getippte Texte, die beim nächsten Mal wahrscheinlich anders sind (Namen, Suchbegriffe, Nachrichten, \
        Beträge, Daten, Projektnamen). Keine Parameter für Texte, die immer gleich bleiben (App-Namen in Spotlight, feste Adressen, Befehle). \
        Wenn der Nutzer einen Namen genannt hat, übernimm ihn.
        """
        guard let raw = await complete(prompt), let json = parseJSON(raw) else { return routine }
        if let n = json["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, name == nil { routine.name = n }
        routine.summary = json["summary"]?.string ?? ""
        let triggers = (json["triggers"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty }
        routine.triggers = Array(([routine.name] + triggers).prefix(5))
        for p in json["params"]?.array ?? [] {
            guard let i = p["step"]?.int ?? Int(p["step"]?.string ?? ""), i >= 1, i <= steps.count, steps[i - 1].kind == .type,
                  let pn = p["name"]?.string, !pn.isEmpty, !routine.params.contains(where: { $0.step == i - 1 }),
                  steps[i - 1].text.range(of: #"^(https?://)?[\w.-]+\.[a-z]{2,}(/\S*)?$"#, options: [.regularExpression, .caseInsensitive]) == nil
            else { continue }
            routine.params.append(.init(name: pn, step: i - 1, example: steps[i - 1].text))
        }
        return routine
    }

    /// Welche Werte nennt die Anfrage für die Platzhalter? Nicht genannte bleiben wie vorgeführt.
    static func values(for r: Routine, request: String) async -> [Int: String] {
        guard !r.params.isEmpty else { return [:] }
        let names = r.params.map { "\"\($0.name)\" (beim Vorführen: „\($0.example)“)" }.joined(separator: ", ")
        let prompt = """
        Gelernter Ablauf „\(r.name)“ mit veränderlichen Werten: \(names).
        Anfrage des Nutzers: „\(request)“
        Welche dieser Werte nennt die Anfrage ausdrücklich? Antworte NUR mit JSON, z. B. {"Empfänger": "Anna"}. \
        Nicht genannte Werte weglassen. Wenn keiner genannt ist: {}.
        """
        guard let raw = await complete(prompt), let json = parseJSON(raw) else { return [:] }
        var out: [Int: String] = [:]
        for p in r.params {
            if let v = json[p.name]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
               request.localizedCaseInsensitiveContains(v) || v.count <= 40 {
                out[p.step] = v
            }
        }
        return out
    }

    private static func parseJSON(_ raw: String) -> JSON? {
        guard let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}"), a < b else { return nil }
        return try? JSON.parse(Data(raw[a...b].utf8))
    }

    /// Kurzes Modell-Gespräch ohne Werkzeuge: Claude, sonst KIT, sonst das lokale Modell.
    static func complete(_ prompt: String) async -> String? {
        let claudeKey = Keychain.get("anthropicKey")
        if !claudeKey.isEmpty {
            var client = ClaudeClient(apiKey: claudeKey, model: Prefs.model)
            client.effort = "low"
            if let r = try? await client.send(system: "Du antwortest ausschließlich mit gültigem JSON.",
                                               messages: [["role": "user", "content": .string(prompt)]], maxTokens: 1200) {
                let text = ClaudeClient.text(of: r)
                if !text.isEmpty { return text }
            }
        }
        if KitToolboxAgent.isConfigured, let r = try? await KitToolboxAgent.quick(prompt), !r.isEmpty { return r }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let s = LanguageModelSession(instructions: "Du antwortest ausschließlich mit gültigem JSON.")
            return try? await s.respond(to: prompt).content
        }
        #endif
        return nil
    }
}

// MARK: - Nachmachen

@MainActor
enum RoutinePlayer {
    /// Spielt den Ablauf ab. `values`: Schrittnummer → Text für Platzhalter.
    static func run(_ r: Routine, values: [Int: String] = [:]) async -> String {
        guard AXIsProcessTrusted() else { MacControl.requestPermissions(force: false); return "Fehler: " + MacControl.permissionHint }
        let demo = Demonstrator.shared
        guard demo.playing == nil, !demo.isRecording else { return "Fehler: Gerade läuft schon ein Ablauf bzw. ich schaue zu." }
        demo.stopPlayback = false
        demo.markPlaying(r.name)
        defer { demo.markPlaying(nil) }
        var lastTyped = ""
        for (i, s) in r.steps.enumerated() {
            if demo.stopPlayback { return "Angehalten bei Schritt \(i + 1) von \(r.steps.count)." }
            try? await Task.sleep(for: .milliseconds(Int(min(max(s.delay, 0.25), 1.2) * 1000)))
            do {
                switch s.kind {
                case .app:
                    try await bringToFront(s)
                case .click:
                    if Safety.isRisky(s.label) {
                        guard await ConfirmGate.shared.ask("Ablauf „\(r.name)“, Schritt \(i + 1): Jetzt „\(s.label)“ in \(s.app) klicken?", offersChange: false) else {
                            return "Abgebrochen vor Schritt \(i + 1) („\(s.label)“) – nicht erlaubt."
                        }
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    try await click(s)
                case .type:
                    let text = values[i] ?? s.text
                    try await requireFront(s)
                    try await MacControl.typeSlowly(text)
                    lastTyped = text
                case .key:
                    let sends = ["return", "enter", "cmd+return", "cmd+enter"].contains(s.text)
                    if sends, !lastTyped.isEmpty, Safety.messagingApps.contains(s.bundle) {
                        guard await ConfirmGate.shared.ask("Ablauf „\(r.name)“ möchte jetzt in \(s.app) senden: „\(lastTyped)“", offersChange: false) else {
                            return "Abgebrochen vor dem Senden – nicht erlaubt."
                        }
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    try await requireFront(s)
                    try MacControl.key(s.text)
                    if sends { lastTyped = "" }
                case .secret:
                    guard await pauseForSecret(app: s.app) else { return "Abgebrochen beim Passwort-Schritt." }
                }
            } catch {
                return "Fehler bei Schritt \(i + 1) (\(s.spoken)): \(error.localizedDescription)"
            }
        }
        Routines.countRun(r.id)
        return "Erledigt: „\(r.name)“ (\(r.steps.count) Schritte)."
    }

    private static func bringToFront(_ s: DemoStep) async throws {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: s.bundle).first {
            app.unhide(); app.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundle) {
            let c = NSWorkspace.OpenConfiguration(); c.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: c)
            try await Task.sleep(for: .milliseconds(800))
        } else {
            _ = try await MacApps.open(s.app)
        }
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.bundleIdentifier != s.bundle {
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    /// Vor Tasten und Klicks: Die App des Schritts muss wirklich vorne sein, sonst landet alles in einer fremden App.
    private static func requireFront(_ s: DemoStep) async throws {
        func isFront() -> Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == s.bundle }
        guard !s.bundle.isEmpty, !isFront() else { return }
        try await bringToFront(s)
        if isFront() { return }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: s.bundle).first, await ConfirmGate.bringBack(app) { return }
        throw err("\(s.app) ließ sich nicht nach vorne holen – nichts getippt oder geklickt.")
    }

    private static func click(_ s: DemoStep) async throws {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: s.bundle).first else {
            throw err("\(s.app) läuft nicht.")
        }
        if app.activationPolicy == .regular { try await requireFront(s) }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        // Element suchen – es kann noch erscheinen (Fenster öffnet sich, Liste lädt)
        if !s.label.isEmpty || !s.identifier.isEmpty {
            for attempt in 0..<16 {
                if let e = AX.find(in: axApp, role: s.role, label: s.label, identifier: s.identifier) {
                    if let c = AX.center(e) { try await SwarmOverlay.shared.reach(c) }
                    if !s.double, !s.right, AX.actions(e).contains("AXPress"), s.role != "AXTextField", s.role != "AXTextArea" {
                        if AXUIElementPerformAction(e, "AXPress" as CFString) == .success {
                            if let c = AX.center(e) { SwarmOverlay.shared.tap(at: c) }
                            return
                        }
                    }
                    if let c = AX.center(e) { try MacControl.click(screenPoint: c, double: s.double, right: s.right); return }
                }
                if attempt == 15 { break }
                try await Task.sleep(for: .milliseconds(300))
            }
            // Ohne eindeutigen Namen (oder nicht wiedergefunden) nur dann an die alte Stelle, wenn das Fenster dasselbe ist
            guard s.relX >= 0, let w = AX.window(named: s.window, in: axApp), !s.window.isEmpty else {
                throw err("„\(s.label)“ finde ich in \(s.app) nicht mehr.")
            }
            try clickRelative(s, in: w)
            return
        }
        if s.relX >= 0, let w = AX.window(named: s.window, in: axApp) ?? AX.focusedWindow(axApp) {
            try clickRelative(s, in: w)
        } else {
            try MacControl.click(screenPoint: CGPoint(x: s.absX, y: s.absY), double: s.double, right: s.right)
        }
    }

    private static func clickRelative(_ s: DemoStep, in w: AXUIElement) throws {
        guard let f = AX.frame(w) else { throw err("Fenster von \(s.app) nicht greifbar.") }
        let p = CGPoint(x: f.minX + s.relX * f.width, y: f.minY + s.relY * f.height)
        try MacControl.click(screenPoint: p, double: s.double, right: s.right)
    }

    /// Passwörter tippt OSKAR nicht nach – der Nutzer gibt sie selbst ein und sagt dann „weiter“.
    private static func pauseForSecret(app: String) async -> Bool {
        let a = NSAlert()
        a.messageText = "Passwort bitte selbst eingeben"
        a.informativeText = "Beim Vorführen hast du hier in \(app) ein Passwort eingegeben. Das trage ich nicht ein. Gib es selbst ein und klicke dann „Weiter“."
        a.addButton(withTitle: "Weiter")
        a.addButton(withTitle: "Abbrechen")
        a.window.level = .modalPanel
        let previous = NSWorkspace.shared.frontmostApplication
        let ok = a.runModal() == .alertFirstButtonReturn
        previous?.activate()
        try? await Task.sleep(for: .milliseconds(300))
        return ok
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.Routine", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}

// MARK: - AX-Helfer

@MainActor
enum AX {
    static func string(_ e: AXUIElement, _ name: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        if let s = v as? String { return s }
        if let a = v as? NSAttributedString { return a.string }
        return nil
    }

    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func children(_ e: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
        return (v as? [AXUIElement]) ?? []
    }

    static func actions(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(e, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    static func frame(_ e: AXUIElement) -> CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv) == .success,
              let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    static func center(_ e: AXUIElement) -> CGPoint? {
        guard let f = frame(e), f.width > 0, f.height > 0 else { return nil }
        return CGPoint(x: f.midX, y: f.midY)
    }

    private static let actionableRoles: Set<String> = [
        "AXButton", "AXRow", "AXCell", "AXMenuItem", "AXMenuBarItem", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXMenuButton", "AXLink", "AXTab", "AXDockItem", "AXSearchField", "AXComboBox", "AXDisclosureTriangle",
        "AXSwitch", "AXSlider", "AXIncrementor", "AXSegmentedControl",
    ]

    /// Das bedienbare Element am Klickpunkt (Text in einer Taste → die Taste).
    static func actionable(_ hit: AXUIElement) -> AXUIElement {
        var node: AXUIElement? = hit
        for _ in 0..<5 {
            guard let n = node else { break }
            let role = string(n, kAXRoleAttribute) ?? ""
            if actionableRoles.contains(role) { return n }
            if role == "AXWindow" || role == "AXApplication" || role == "AXWebArea" { break }
            node = element(n, kAXParentAttribute)
        }
        return hit
    }

    /// Wiedererkennbarer Name eines Elements – nicht der Inhalt von Eingabefeldern (der ändert sich).
    static func label(_ e: AXUIElement) -> String {
        let role = string(e, kAXRoleAttribute) ?? ""
        let input = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role)
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
            if let s = string(e, attr)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return clip(s) }
        }
        if !input, let v = string(e, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { return clip(v) }
        if !input {
            var texts: [String] = []
            collect(e, depth: 0, into: &texts)
            return clip(texts.prefix(2).joined(separator: " "))
        }
        return ""
    }

    private static func collect(_ e: AXUIElement, depth: Int, into t: inout [String]) {
        guard depth < 4, t.count < 2 else { return }
        for c in children(e) {
            let role = string(c, kAXRoleAttribute) ?? ""
            if role == "AXStaticText" || role == "AXHeading",
               let v = (string(c, kAXValueAttribute) ?? string(c, kAXTitleAttribute))?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                t.append(v)
            }
            collect(c, depth: depth + 1, into: &t)
            if t.count >= 2 { return }
        }
    }

    private static func clip(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 80 ? String(flat.prefix(80)) : flat
    }

    static func window(of e: AXUIElement) -> AXUIElement? {
        if let w = element(e, kAXWindowAttribute) { return w }
        var node: AXUIElement? = e
        for _ in 0..<30 {
            guard let n = node else { return nil }
            if string(n, kAXRoleAttribute) == "AXWindow" { return n }
            node = element(n, kAXParentAttribute)
        }
        return nil
    }

    static func focusedWindow(_ app: AXUIElement) -> AXUIElement? { element(app, kAXFocusedWindowAttribute) }

    static func window(named title: String, in app: AXUIElement) -> AXUIElement? {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v)
        let windows = (v as? [AXUIElement]) ?? []
        if !title.isEmpty, let w = windows.first(where: { string($0, kAXTitleAttribute) == title }) { return w }
        return focusedWindow(app) ?? windows.first
    }

    static func focusedIsSecure() -> Bool {
        guard let f = element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return false }
        return string(f, kAXSubroleAttribute) == "AXSecureTextField" || string(f, kAXRoleAttribute) == "AXSecureTextField"
    }

    /// Sucht ein Element wieder: zuerst im vorderen Fenster, dann in der ganzen App (inkl. Menüleiste).
    static func find(in app: AXUIElement, role: String, label: String, identifier: String) -> AXUIElement? {
        let want = Routines.norm(label)
        var best: (AXUIElement, Int)?
        func score(_ e: AXUIElement) -> Int {
            let r = string(e, kAXRoleAttribute) ?? ""
            var s = 0
            if !identifier.isEmpty, string(e, "AXIdentifier") == identifier { s += 3 }
            // Name nur bei passender Rolle vergleichen – das Lesen von Texten ist teuer
            if s == 0, !role.isEmpty, r != role { return 0 }
            if !want.isEmpty {
                let l = Routines.norm(self.label(e))
                if l == want { s += 2 } else if !l.isEmpty, l.count >= 3, l.contains(want) || want.contains(l) { s += 1 }
            }
            if s > 0, r == role { s += 1 }
            return s
        }
        var roots: [AXUIElement] = []
        if let w = focusedWindow(app) { roots.append(w) }
        roots.append(app)
        var seen = 0
        for root in roots {
            var queue: [(AXUIElement, Int)] = [(root, 0)]
            while !queue.isEmpty, seen < 5000 {
                let (e, d) = queue.removeFirst()
                seen += 1
                let sc = score(e)
                if sc >= 3, best == nil || sc > best!.1 { best = (e, sc); if sc >= 4 { return e } }
                if d < 30 { queue.append(contentsOf: children(e).map { ($0, d + 1) }) }
            }
            if let best { return best.0 }
        }
        return best?.0
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
#endif
