import Foundation
import Security

/// Kleine Keychain-Hülle für Geheimnisse (API-Keys).
enum Keychain {
    private static let service = "de.oskar.assistant"

    static func get(_ key: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func set(_ key: String, _ value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Nicht-geheime Einstellungen (UserDefaults).
enum Prefs {
    private static let d = UserDefaults.standard

    static var engine: AIEngine {
        get { AIEngine(rawValue: d.string(forKey: "engine") ?? "") ?? .auto }
        set { d.set(newValue.rawValue, forKey: "engine") }
    }
    /// Welches Modell auf dem Gerät antwortet: Apple Intelligence oder (nur Mac) das geladene Qwen.
    static var localBrain: LocalBrainChoice {
        get { LocalBrainChoice(rawValue: d.string(forKey: "localBrain") ?? "") ?? .apple }
        set { d.set(newValue.rawValue, forKey: "localBrain") }
    }
    static var kitBaseURL: String {
        get { d.string(forKey: "kitBaseURL") ?? KitToolboxAgent.defaultBaseURL }
        set { d.set(newValue, forKey: "kitBaseURL") }
    }
    static var kitModel: String {
        get { d.string(forKey: "kitModel") ?? "" }
        set { d.set(newValue, forKey: "kitModel") }
    }
    /// Nicht jedes Toolbox-Modell kann Function Calling – dann hier abschalten.
    static var kitToolsEnabled: Bool {
        get { d.object(forKey: "kitTools") as? Bool ?? true }
        set { d.set(newValue, forKey: "kitTools") }
    }
    static var model: String {
        get { d.string(forKey: "model") ?? "claude-opus-5-5" }
        set { d.set(newValue, forKey: "model") }
    }
    /// Schnelles Claude-Modell für gesprochene Plauder-Runden (kurze Fragen ohne Mac-Steuerung).
    static var fastModel: String {
        get { d.string(forKey: "fastModel") ?? "claude-haiku-5-5" }
        set { d.set(newValue, forKey: "fastModel") }
    }
    /// Gesprochene Plauder-Runden mit dem schnellen Modell beantworten.
    static var fastVoice: Bool {
        get { d.object(forKey: "fastVoice") as? Bool ?? true }
        set { d.set(newValue, forKey: "fastVoice") }
    }
    /// Antworten vorlesen, während sie noch entstehen (Streaming), statt erst am Ende.
    static var streamSpeech: Bool {
        get { d.object(forKey: "streamSpeech") as? Bool ?? true }
        set { d.set(newValue, forKey: "streamSpeech") }
    }
    /// Gesichter in Kamerabildern verpixeln, bevor sie beim Mitschauen ans Modell gehen (Einstellungen → Privatsphäre).
    static var blurFaces: Bool {
        get { d.bool(forKey: "blurFaces") }
        set { d.set(newValue, forKey: "blurFaces") }
    }
    /// Kurzer Laut („Hm, …“), wenn das Nachdenken länger dauert.
    static var fillers: Bool {
        get { d.object(forKey: "fillers") as? Bool ?? true }
        set { d.set(newValue, forKey: "fillers") }
    }
    /// Gelegentliches „mhm“, wenn der Nutzer länger erzählt (Gesprächsmodus).
    static var backchannels: Bool {
        get { d.object(forKey: "backchannels") as? Bool ?? true }
        set { d.set(newValue, forKey: "backchannels") }
    }
    /// Sprechtempo leicht ans Tempo des Nutzers angleichen.
    static var mirrorTempo: Bool {
        get { d.object(forKey: "mirrorTempo") as? Bool ?? true }
        set { d.set(newValue, forKey: "mirrorTempo") }
    }
    /// Lautstärke und Lebhaftigkeit der Stimme an den Nutzer angleichen (leise gefragt → leiser geantwortet).
    static var mirrorVoice: Bool {
        get { d.object(forKey: "mirrorVoice") as? Bool ?? true }
        set { d.set(newValue, forKey: "mirrorVoice") }
    }
    /// Eigene Stimme: vor längeren Sätzen leise atmen (Atemzüge aus der Stimmprobe).
    static var breaths: Bool {
        get { d.object(forKey: "breaths") as? Bool ?? true }
        set { d.set(newValue, forKey: "breaths") }
    }
    /// Raumklang: ein Hauch Hall, damit die Stimme im Raum statt im Kopfhörer klingt. Zum Testen – aus, bis eingeschaltet.
    static var roomSound: Bool {
        get { d.object(forKey: "roomSound") as? Bool ?? false }
        set { d.set(newValue, forKey: "roomSound") }
    }
    /// Stärke des Raumklangs in Prozent Hall (2–10).
    static var roomAmount: Double {
        get { d.object(forKey: "roomAmount") as? Double ?? 4 }
        set { d.set(newValue, forKey: "roomAmount") }
    }
    /// Lachen: bei [lachen]/[schmunzeln] kurz lachen (eigene Stimme mit erzeugten Lach-Clips, sonst nur sichtbar).
    static var laughter: Bool {
        get { d.object(forKey: "laughter") as? Bool ?? true }
        set { d.set(newValue, forKey: "laughter") }
    }
    /// Offene Fäden: später nachfragen, wie etwas ausgegangen ist (höchstens einmal am Tag).
    static var openThreads: Bool {
        get { d.object(forKey: "openThreads") as? Bool ?? true }
        set { d.set(newValue, forKey: "openThreads") }
    }
    /// Eigene Vorlieben und Meinungen merken und dabei bleiben.
    static var selfFacts: Bool {
        get { d.object(forKey: "selfFacts") as? Bool ?? true }
        set { d.set(newValue, forKey: "selfFacts") }
    }
    /// Wortfindungshilfe: hängt der Nutzer an einem Wort, leise das gesuchte Wort anbieten.
    static var wordFinder: Bool {
        get { d.object(forKey: "wordFinder") as? Bool ?? true }
        set { d.set(newValue, forKey: "wordFinder") }
    }
    /// Gewohnheiten: selten bemerken, wenn etwas anders ist als sonst (z. B. ungewöhnlich früh wach).
    static var noticeHabits: Bool {
        get { d.object(forKey: "noticeHabits") as? Bool ?? true }
        set { d.set(newValue, forKey: "noticeHabits") }
    }
    /// Gesprächsmodus am Mac: Echounterdrückung, damit OSKAR sich über die Lautsprecher nicht selbst hört.
    static var echoCancel: Bool {
        get { d.object(forKey: "echoCancel") as? Bool ?? true }
        set { d.set(newValue, forKey: "echoCancel") }
    }
    /// Kamera als Gesprächssignal: Bewegt sich der Mund noch, ist der Nutzer nicht fertig (nur Gesprächsmodus, Mac).
    static var lipTurnCue: Bool {
        get { d.bool(forKey: "lipTurnCue") }
        set { d.set(newValue, forKey: "lipTurnCue") }
    }
    /// Schon während der Nutzer spricht nachschlagen, was er vermutlich wissen will (Wetter, Termine).
    static var speculate: Bool {
        get { d.object(forKey: "speculate") as? Bool ?? true }
        set { d.set(newValue, forKey: "speculate") }
    }
    /// "de-DE" oder "en-US" – Sprache für Spracherkennung und Standardstimme.
    static var language: String {
        get { d.string(forKey: "language") ?? (Locale.current.language.languageCode?.identifier == "en" ? "en-US" : "de-DE") }
        set { d.set(newValue, forKey: "language") }
    }
    /// Sprachen, in denen OSKAR zusätzlich gleichzeitig zuhört (erkennt selbst, welche gesprochen wird).
    static var listenLanguages: [String] {
        get { d.stringArray(forKey: "listenLanguages") ?? ["de-DE", "en-US"] }
        set { d.set(newValue, forKey: "listenLanguages") }
    }
    /// Optional – an diesem Tag gibt es ein Geburtstags-Briefing samt Song.
    static var birthday: Date? {
        get { d.object(forKey: "birthday") as? Date }
        set { d.set(newValue, forKey: "birthday") }
    }
    static var userName: String {
        get { d.string(forKey: "userName") ?? "" }
        set { d.set(newValue, forKey: "userName") }
    }
    /// Mac: darf OSKAR Maus/Tastatur steuern? Standard aus.
    static var computerControl: Bool {
        get { d.bool(forKey: "computerControl") }
        set { d.set(newValue, forKey: "computerControl") }
    }
    /// Schwarm bewegt sich passend zur Stimmung des laufenden Songs.
    /// Vom Nutzer gewählte Stimme (Identifier), leer = automatisch die beste.
    static var voiceID: String {
        get { d.string(forKey: "voiceID") ?? "" }
        set { d.set(newValue, forKey: "voiceID") }
    }
    /// Eigene Stimme: Feinheit des Klangs (Rechenschritte, 4 = schnell, 6 = ausgewogen, 10 = fein).
    static var cloneVoiceSteps: Int {
        get { d.object(forKey: "cloneVoiceSteps") as? Int ?? 6 }
        set { d.set(newValue, forKey: "cloneVoiceSteps") }
    }
    /// Grund-Sprechtempo (1.0 = normal). Emotionen variieren davon ausgehend nur leicht.
    static var speechRate: Double {
        get { (d.object(forKey: "speechRate") as? Double).map { min(1.5, max(0.7, $0)) } ?? 1.0 }
        set { d.set(newValue, forKey: "speechRate") }
    }
    static var musicVisualizer: Bool {
        get { d.object(forKey: "musicVisualizer") as? Bool ?? true }
        set { d.set(newValue, forKey: "musicVisualizer") }
    }
    /// Zuletzt gespielte Songs, damit SafeWake nicht jeden Tag dasselbe wählt.
    static var recentSongs: [String] {
        get { d.stringArray(forKey: "recentSongs") ?? [] }
        set { d.set(Array(newValue.suffix(14)), forKey: "recentSongs") }
    }
}
