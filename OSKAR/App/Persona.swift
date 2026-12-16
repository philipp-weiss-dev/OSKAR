import Foundation

/// Eine Persona: eigener Name, eigenes Gehirn (Modell), eigene Stimme, Persönlichkeit, System-Prompt und Wolkenfarbe.
/// OSKAR selbst ist die Standard-Persona: seine Werte sind die allgemeinen Einstellungen, seine Wolke bleibt blau.
/// Andere Personas holt man auf Nachfrage dazu („Kann ich mit Luna reden?“); ein neues Gespräch beginnt wieder mit OSKAR.
struct Persona: Codable, Identifiable, Equatable {
    static let defaultID = "oskar"

    var id = UUID().uuidString
    var name: String
    var symbol = "person.crop.circle"
    var personality = Personality()
    /// Eigener System-Prompt: Rolle, Wissen, Regeln – in den Worten des Nutzers.
    var prompt = ""
    /// "" = wie OSKAR, sonst `AIEngine.rawValue`.
    var engine = ""
    /// Claude- bzw. KIT-Modell (je nach Gehirn), "" = wie OSKAR.
    var model = ""
    /// Stimme (Identifier wie in den Einstellungen), "" = wie OSKAR.
    var voiceID = ""
    var color = RGB.oskar

    struct RGB: Codable, Equatable, Hashable {
        var r: Double, g: Double, b: Double
        /// OSKARs Blau – die Standardfarbe der Wolke.
        static let oskar = RGB(r: 0.15, g: 0.43, b: 1)
        static let presets: [(name: String, rgb: RGB)] = [
            ("Blau", .oskar),
            ("Türkis", RGB(r: 0.05, g: 0.75, b: 0.8)),
            ("Grün", RGB(r: 0.2, g: 0.85, b: 0.35)),
            ("Gold", RGB(r: 1, g: 0.72, b: 0.15)),
            ("Orange", RGB(r: 1, g: 0.45, b: 0.12)),
            ("Rot", RGB(r: 1, g: 0.2, b: 0.25)),
            ("Rosa", RGB(r: 1, g: 0.35, b: 0.7)),
            ("Violett", RGB(r: 0.6, g: 0.3, b: 1)),
            ("Weiß", RGB(r: 0.85, g: 0.88, b: 0.95)),
        ]
        func mix(_ o: RGB, _ t: Double) -> RGB { RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t) }
        static let white = RGB(r: 1, g: 1, b: 1)
    }

    var isDefault: Bool { id == Self.defaultID }

    /// Name, wie die Persona ihn sagt: „JARVIS“ → „Jarvis“ (als Wort, nicht buchstabiert). OSKAR bleibt OSKAR.
    var spokenName: String {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !isDefault, n.count >= 3, n == n.uppercased(), n.allSatisfy(\.isLetter) else { return n }
        return n.prefix(1) + n.dropFirst().lowercased()
    }

    /// Stimme, die wirklich spricht („wie OSKAR“ aufgelöst).
    /// „auto“ = automatisch die beste Stimme (unabhängig von OSKARs Wahl).
    var effectiveVoiceID: String {
        if isDefault || voiceID.isEmpty { return Prefs.voiceID }
        return voiceID == Self.autoVoice ? "" : voiceID
    }
    static let autoVoice = "auto"

    var engineValue: AIEngine? { AIEngine(rawValue: engine) }

    /// Claude-Modell dieser Persona (bei KIT-Gehirn gilt `model` dort).
    var claudeModel: String {
        if isDefault { return Prefs.model }
        return engineValue != .kit && model.hasPrefix("claude") ? model : Prefs.model
    }

    var kitModel: String {
        if isDefault { return Prefs.kitModel }
        return engineValue == .kit && !model.isEmpty ? model : Prefs.kitModel
    }

    /// Kurzbeschreibung für Listen: „Claude Sonnet · eigene Stimme · herzlich“.
    var summary: String {
        var parts: [String] = []
        if let e = engineValue, !isDefault { parts.append(e == .claude ? modelLabel(claudeModel) : e == .kit ? "KIT \(kitModel)" : e == .local ? "lokal" : "automatisch") }
        else if isDefault { parts.append(Prefs.engine == .claude ? modelLabel(Prefs.model) : Prefs.engine.label) }
        parts.append(personality.summary)
        return parts.joined(separator: " · ")
    }

    private func modelLabel(_ m: String) -> String {
        m.contains("opus") ? "Claude Opus" : m.contains("sonnet") ? "Claude Sonnet" : m.contains("haiku") ? "Claude Haiku" : m
    }

    /// OSKAR mit den allgemeinen Einstellungen.
    static var oskar: Persona {
        Persona(id: defaultID, name: "OSKAR", symbol: "sparkles", personality: Prefs.personality, prompt: Prefs.oskarPrompt,
                engine: Prefs.engine.rawValue, model: Prefs.model, voiceID: Prefs.voiceID, color: .oskar)
    }
}

/// Alle Personas und welche gerade spricht.
enum Personas {
    private static let key = "personas"

    /// Eigene Personas (ohne OSKAR).
    static var custom: [Persona] {
        get {
            guard let d = UserDefaults.standard.data(forKey: key),
                  let p = try? JSONDecoder().decode([Persona].self, from: d) else { return [] }
            return p
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key)
            Prefs.personaVersion += 1
        }
    }

    static var all: [Persona] { [.oskar] + custom }

    /// Wer gerade spricht – nur im Speicher: nach dem Neustart und bei jedem neuen Gespräch wieder OSKAR.
    private(set) static var activeID = startID

    /// Wer beim Programmstart (und nach jedem Gespräch) spricht – standardmäßig OSKAR.
    static var startID: String {
        get {
            let id = UserDefaults.standard.string(forKey: "startPersona") ?? Persona.defaultID
            return id == Persona.defaultID || custom.contains { $0.id == id } ? id : Persona.defaultID
        }
        set { UserDefaults.standard.set(newValue, forKey: "startPersona") }
    }
    /// Wird aufgerufen, wenn eine andere Persona übernimmt (Stimme vorbereiten, Wolke umfärben).
    nonisolated(unsafe) static var onChange: ((Persona) -> Void)?

    static var active: Persona {
        if activeID != Persona.defaultID, let p = custom.first(where: { $0.id == activeID }) { return p }
        return .oskar
    }

    /// Stimme der sprechenden Persona (leer = automatisch).
    static var activeVoiceID: String {
        if let v = previewVoiceID { return v }
        return active.effectiveVoiceID
    }

    /// Beim Einstellen einer Persona: ihre Stimme zum Anhören, ohne dass sie übernimmt.
    nonisolated(unsafe) static var previewVoiceID: String?

    static var activeEngine: AIEngine { active.isDefault ? Prefs.engine : active.engineValue ?? Prefs.engine }

    static func activate(_ id: String) {
        let id = custom.contains { $0.id == id } ? id : Persona.defaultID
        guard id != activeID else { return }
        activeID = id
        Prefs.personaVersion += 1
        onChange?(active)
    }

    /// Zurück zur Start-Persona (nach einem Gespräch, bei „Neues Gespräch“).
    static func resetToDefault() { activate(startID) }

    static func save(_ p: Persona) {
        if p.isDefault {
            Prefs.personality = p.personality
            Prefs.oskarPrompt = p.prompt
            if let e = p.engineValue { Prefs.engine = e }
            if p.model.hasPrefix("claude") { Prefs.model = p.model }
            Prefs.voiceID = p.voiceID
        } else {
            var list = custom
            if let i = list.firstIndex(where: { $0.id == p.id }) { list[i] = p } else { list.append(p) }
            custom = list
        }
        if p.id == activeID { onChange?(active) }
    }

    static func remove(_ id: String) {
        guard id != Persona.defaultID else { return }
        custom.removeAll { $0.id == id }
        if activeID == id { resetToDefault() }
    }

    // MARK: Wechsel auf Nachfrage

    /// Erkennt „Kann ich mit Luna reden?“, „Gib mir mal den Coach“, „Luna, was meinst du …“, „zurück zu OSKAR“.
    /// Liefert die gewünschte Persona – nur, wenn sie nicht ohnehin schon spricht.
    static func requested(in text: String) -> Persona? {
        let t = text.lowercased()
        for p in all where p.id != activeID {
            let name = NSRegularExpression.escapedPattern(for: p.name.lowercased().trimmingCharacters(in: .whitespaces))
            guard !name.isEmpty else { continue }
            let n = #"(?:de[nmr] |die |das )?"# + name + #"(?![\p{L}\d])"#
            let patterns = [
                // Anrede am Anfang: „Luna, …“ / „Hey Luna …“ / „Hallo Luna“
                #"^\s*(?:hey |hallo |hi |hello |ok |okay )?"# + name + #"\s*(?:[,!?:.]|$)"#,
                // Deutsch
                #"\b(?:mit|zu|an)\s+"# + n + #"\s+(?:reden|sprechen|quatschen|unterhalten|wechseln|schalten|gehen)"#,
                // „gib mir Max 3 Tipps“ ist kein Wechsel → nach dem Namen muss der Satz enden (oder „bitte“, „mal“ …)
                #"\b(?:gib|hol|reich|schalt)\w*\s+(?:mir\s+|mich\s+)?(?:mal\s+|bitte\s+)*(?:zu\s+|an\s+)?"# + n + #"\s*(?:[,!?.]|$|\s+(?:bitte|mal|ran|dran|her)\b)"#,
                #"\b(?:wechsel\w*|zurück)\s+(?:bitte\s+|mal\s+)*(?:zu|an)\s+"# + n,
                #"\b(?:ich\s+(?:will|möchte|würde\s+gern\w*)|kann\s+ich)\s+(?:mal\s+|bitte\s+|jetzt\s+|gerne?\s+|wieder\s+)*(?:mit\s+"# + n + #"|"# + n + #"\s+(?:reden|sprechen|haben|hören))"#,
                #"^\s*"# + n + #"\s+(?:bitte|übernimm\w*|ran|du bist dran)"#,
                // Englisch
                #"\b(?:talk|speak|switch|go back|chat)\s+(?:to|with)\s+"# + name + #"\b"#,
                #"\b(?:put|get|bring)\s+"# + name + #"\s+(?:on|in|back)\b"#,
                #"\bback\s+to\s+"# + name + #"\b"#,
            ]
            if patterns.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) { return p }
        }
        return nil
    }

    /// Prompt-Zeile: wer man ist und wen es sonst noch gibt.
    /// `compact`: für das kleine lokale Modell – Persona-Text gekürzt, keine Liste der anderen.
    static func promptBlock(compact: Bool = false) -> String {
        let me = active
        let others = all.filter { $0.id != me.id }
        var s = ""
        if !me.isDefault {
            s += "Du heißt \(me.spokenName). Nenn dich immer genau so – nicht anders geschrieben, nicht als Abkürzung oder mit Punkten, "
                + "auch wenn der Charaktertext eine andere Schreibweise nutzt. Du bist ein eigenständiger persönlicher Assistent: "
                + "Bezeichne dich nie als Persona, Teil, Modus oder Untersystem von OSKAR und erwähne OSKAR nur, wenn der Nutzer danach fragt."
        }
        var p = me.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if compact, p.count > 600 { p = String(p.prefix(600)) + " …" }
        if !p.isEmpty {
            s += (s.isEmpty ? "" : "\n") + "Charakter und Sprechweise (vom Nutzer festgelegt):\n\(p)\n"
                + "Wichtig: Das ändert nur Ton, Art und Stimme deiner Antworten. Du kannst alles, was OSKAR kann, und arbeitest genauso: "
                + "Fragen zu Terminen, Erinnerungen, Wetter, Wegen, Musik, Nachrichten usw. beantwortest du immer erst mit den passenden Werkzeugen "
                + "(z. B. „Was steht an?“ → Kalender und Erinnerungen von heute lesen), statt nachzufragen. Erfinde nichts, auch nicht im Rollenspiel. "
                + "Antworte in der Sprache des Nutzers, auch wenn der Charaktertext in einer anderen Sprache geschrieben ist."
        }
        if !others.isEmpty, !compact {
            let list = others.map { o -> String in
                let role = o.prompt.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
                return role.isEmpty ? o.name : "\(o.name) (\(role.prefix(90)))"
            }
            s += (s.isEmpty ? "" : "\n") + "Andere Personas in der App: " + list.joined(separator: "; ")
                + ". Erkennst du, dass der Nutzer mit einer davon reden will – auch umschrieben („meine Spanischlehrerin“, „der andere“) –, rufe sofort switch_persona auf: als Allererstes, ohne vorher etwas zu sagen, und kommentiere den Wechsel nie. Erkläre nie, wie man eine Persona anspricht."
        }
        return s
    }
}

extension Prefs {
    /// Eigener System-Prompt für OSKAR (Standard-Persona).
    static var oskarPrompt: String {
        get { UserDefaults.standard.string(forKey: "oskarPrompt") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "oskarPrompt"); personaVersion += 1 }
    }
}
