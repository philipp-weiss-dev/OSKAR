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
            AppIconSync.refresh()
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
        set {
            UserDefaults.standard.set(newValue, forKey: "startPersona")
            AppIconSync.refresh()
        }
    }

    /// Die Persona „Beim Start“ – ihre Farbe trägt auch das App-Icon.
    static var start: Persona {
        let id = startID
        return custom.first { $0.id == id } ?? .oskar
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
        let t = canonicalNames(in: text).lowercased()
        for p in all where p.id != activeID {
            let name = NSRegularExpression.escapedPattern(for: p.name.lowercased().trimmingCharacters(in: .whitespaces))
            guard !name.isEmpty else { continue }
            let n = #"(?:de[nmr] |die |das )?"# + name + #"(?![\p{L}\d])"#
            // Füllwörter zwischen Verb und Name: „gib mir bitte wieder mal Oskar“
            let fill = #"(?:(?:mir|mich|mal|bitte|wieder|jetzt|doch|nochmal|gerne?|lieber|schnell)\s+)*"#
            let tail = #"\s*(?:[,!?.]|$|\s+(?:bitte|mal|ran|dran|her|zurück|wieder|back|um)\b)"#
            let patterns = [
                // Anrede am Anfang: „Luna, …“ / „Hey Luna …“ / „Hallo Luna“ / nur der Name
                #"^\s*(?:hey |hallo |hi |hello |ok |okay |jo |yo )?"# + name + #"\s*(?:[,!?:.]|$)"#,
                // „Hey Luna wie wird das Wetter“ – gesprochen fehlt das Komma oft
                #"^\s*hey,?\s+"# + name + #"(?![\p{L}\d])"#,
                // Deutsch
                #"\b(?:mit|zu|an)\s+"# + fill + n + #"\s+(?:\S+\s+){0,3}(?:reden|sprechen|quatschen|unterhalten|wechseln|schalten|gehen)"#,
                // „gib mir Max 3 Tipps“ ist kein Wechsel → nach dem Namen muss der Satz enden (oder „bitte“, „zurück“ …)
                #"\b(?:gib|hol|reich|schalt|bring|stell)\w*\s+"# + fill + #"(?:zu\s+|an\s+|auf\s+)?"# + n + tail,
                #"\b(?:wechs[e]?l\w*|zurück|wieder|back)\s+"# + fill + #"(?:zu|an|auf|to)\s+"# + n,
                #"\b(?:ich\s+(?:will|möchte|hätte\s+gern\w*|würde\s+gern\w*)|kann\s+ich|darf\s+ich|lass\s+mich)\s+"# + fill
                    + #"(?:mit\s+"# + n + #"|"# + n + #"(?:\s+(?:reden|sprechen|haben|hören|zurück|wieder)|\s*(?:[,!?.]|$)))"#,
                #"^\s*"# + n + #"\s+(?:bitte|übernimm\w*|ran|du bist dran|komm\w*|zurück|wieder|bist du da|wo bist du)"#,
                #"\bwo\s+(?:ist|bist)\s+(?:du\s+)?"# + n + #"\s*(?:[,!?.]|$|\s+(?:hin|abgeblieben|geblieben)\b)"#,
                #"\b"# + n + #"\s+(?:soll|muss|darf)\s+(?:\S+\s+){0,2}(?:übernehmen|zurück\w*|wieder\s+\S+|ran)"#,
                // Englisch
                #"\b(?:talk|speak|switch|go back|chat|change)\s+(?:back\s+)?(?:to|with)\s+"# + name + #"\b"#,
                #"\b(?:put|get|bring)\s+"# + name + #"\s+(?:on|in|back)\b"#,
                #"\b(?:i\s+want|give\s+me)\s+"# + name + #"(?:\s+back)?\s*(?:[,!?.]|$)"#,
                #"\bback\s+to\s+"# + name + #"\b"#,
            ]
            if patterns.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) { return p }
        }
        return nil
    }

    /// Ersetzt Wörter, die wie ein Persona-Name klingen, durch den Namen – die Spracherkennung schreibt „Oskar“ gern
    /// „Oscar“, „Jarvis“ als „Javis“ oder „Ultron“ als „Ultran“. Verglichen wird eine grobe Lautform; nur bei Namen ab
    /// vier Buchstaben und nur, wenn die Lautform eindeutig zu einer Persona passt.
    static func canonicalNames(in text: String) -> String {
        let names = all.map { ($0.name, Self.soundKey($0.name)) }.filter { $0.0.count >= 4 && $0.1.count >= 3 }
        guard !names.isEmpty else { return text }
        var out = ""
        var word = ""
        func flush() {
            if !word.isEmpty {
                let key = Self.soundKey(word)
                let hits = names.filter { $0.1 == key || (key.count >= 4 && Self.oneEditApart(key, $0.1)) }
                out += hits.count == 1 && word.lowercased() != hits[0].0.lowercased() ? hits[0].0 : word
                word = ""
            }
        }
        for c in text {
            if c.isLetter || c.isNumber { word.append(c) } else { flush(); out.append(c) }
        }
        flush()
        return out
    }

    /// Grobe Lautform (ähnlich Kölner Phonetik): c/ck/k/q → k, ph/v → f, w → v, z/ß → s, th/dt → t, Dehnungs-h und
    /// doppelte Buchstaben weg, Vokale außer dem ersten zusammengefasst.
    static func soundKey(_ word: String) -> String {
        var w = word.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        for (a, b) in [("sch", "s"), ("ch", "k"), ("ck", "k"), ("ph", "f"), ("th", "t"), ("dt", "t"), ("qu", "kv"),
                       ("c", "k"), ("q", "k"), ("v", "f"), ("w", "v"), ("z", "s"), ("ß", "s"), ("x", "ks"), ("y", "i"),
                       ("ie", "i"), ("ei", "ai"), ("ey", "ai")] {
            w = w.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        var prev: Character = " "
        for (i, c) in w.enumerated() where c.isLetter {
            if c == "h", i > 0 { continue }
            let vowel = "aeiou".contains(c)
            let k: Character = vowel && i > 0 ? "a" : c
            if k != prev { out.append(k) }
            prev = k
        }
        // Auslaut-Vokal und -r schwanken in der Erkennung („Oska“, „Oskar“, „Oscar“)
        while let l = out.last, out.count > 3, "ar".contains(l) { out.removeLast() }
        return out
    }

    private static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count && j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count > y.count { i += 1 } else if y.count > x.count { j += 1 } else { i += 1; j += 1 }
        }
        return edits + (x.count - i) + (y.count - j) <= 1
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
