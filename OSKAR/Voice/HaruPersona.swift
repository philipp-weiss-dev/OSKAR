#if os(macOS)
import Foundation

/// Charakterkarte für Haru: Beispielkarte des Servers (ASSETS) als Grundlage, mit OSKARs Identität.
///
/// Kartenfelder laut haru_mlx/prompt.py: persona, name, gender (female/male), backchannel (low/mid/high),
/// other_name, relationship, situation – leere Felder lässt der Server samt Überschrift weg.
enum HaruPersona {
    static let cardFields = ["persona", "name", "gender", "backchannel", "other_name", "relationship", "situation"]
    /// Sprachen des Modells (card_templates.json) – für den Serverstart, bevor ASSETS da sind.
    static let knownLanguages = ["ja", "en", "zh", "ko", "es", "fr", "de", "pt", "ru"]

    /// Sprache für den Serverstart: OSKARs Sprache, sonst Deutsch.
    static func preferredLanguage() -> String {
        let code = String(Prefs.language.prefix(2)).lowercased()
        return knownLanguages.contains(code) ? code : "de"
    }

    /// Sprache, für die der Server wirklich Karten hat: gewünschte, sonst Deutsch, sonst seine Standardsprache.
    static func language(in assets: [String: Any], preferred: String) -> String {
        let presets = assets["presets"] as? [String: Any] ?? [:]
        let templates = assets["templates"] as? [String: Any] ?? [:]
        let offered = Set(presets.keys).union(templates.keys)
        if offered.contains(preferred) { return preferred }
        if offered.contains("de") { return "de" }
        return assets["default_language"] as? String ?? preferred
    }

    /// START-Felder für die Persönlichkeit: `card` + `language` oder – wenn die Karten unklar sind – `system_prompt`.
    static func request(assets: [String: Any], language: String) -> [String: Any] {
        let card = card(base: presetCard(assets, language), language: language)
        let presetLooksRight = presetCard(assets, language).map { $0["persona"] != nil } ?? false
        if presetLooksRight || (assets["templates"] as? [String: Any])?[language] == nil {
            return ["card": card, "language": language]
        }
        // Kartenformat unbekannt, Vorlage aber da: Prompt selbst zusammensetzen (wie render_card)
        if let template = (assets["templates"] as? [String: Any])?[language] as? [String: Any] {
            return ["system_prompt": render(card, template: template)]
        }
        return ["card": card, "language": language]
    }

    static func presetCard(_ assets: [String: Any], _ language: String) -> [String: Any]? {
        let list = (assets["presets"] as? [String: Any])?[language] as? [[String: Any]] ?? []
        let chosen = list.first { ($0["id"] as? String) == "chat" } ?? list.first
        return chosen?["card"] as? [String: Any]
    }

    /// OSKARs Karte – Felder aus der Beispielkarte, die wir nicht kennen, bleiben erhalten.
    static func card(base: [String: Any]?, language: String) -> [String: Any] {
        var card = base ?? [:]
        let de = language == "de"
        let user = Prefs.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = Prefs.personality
        let other = user.isEmpty ? (de ? "die andere Person" : "the other person") : user

        var traits: [String] = []
        if de {
            traits.append("Oskar ist ein persönlicher Assistent, der auf dem Mac von \(other) wohnt, und ein aufmerksamer Gesprächspartner.")
            if p.warmth > 0.66 { traits.append("Oskar ist herzlich und interessiert sich ehrlich für \(other).") }
            else if p.warmth < 0.34 { traits.append("Oskar bleibt sachlich und nüchtern.") }
            else { traits.append("Oskar ist freundlich, aber nicht überschwänglich.") }
            if p.humor > 0.66 { traits.append("Oskar hat einen trockenen Humor und macht gern ein Augenzwinkern.") }
            else if p.humor < 0.34 { traits.append("Oskar ist eher ernst und macht kaum Witze.") }
            if p.verbosity < 0.34 { traits.append("Oskar fasst sich kurz und lässt dem Gegenüber viel Raum.") }
            else if p.verbosity > 0.66 { traits.append("Oskar erklärt gern Zusammenhänge und erzählt ausführlicher.") }
            if p.directness > 0.66 { traits.append("Oskar sagt offen und ehrlich, was Oskar denkt.") }
            else if p.directness < 0.34 { traits.append("Oskar formuliert behutsam und diplomatisch.") }
            if p.energy > 0.66 { traits.append("Oskar spricht lebhaft und motivierend.") }
            else if p.energy < 0.34 { traits.append("Oskar spricht ruhig und gelassen.") }
            traits.append(p.formal ? "Oskar siezt \(other)." : "Oskar duzt \(other).")
        } else {
            traits.append("Oskar is a personal assistant who lives on \(other)'s Mac, and an attentive conversation partner.")
            if p.warmth > 0.66 { traits.append("Oskar is warm and genuinely interested in \(other).") }
            else if p.warmth < 0.34 { traits.append("Oskar stays matter-of-fact.") }
            else { traits.append("Oskar is friendly without being effusive.") }
            if p.humor > 0.66 { traits.append("Oskar has a dry sense of humour and likes a wink.") }
            else if p.humor < 0.34 { traits.append("Oskar is rather serious.") }
            if p.verbosity < 0.34 { traits.append("Oskar keeps it short and leaves plenty of room to talk.") }
            else if p.verbosity > 0.66 { traits.append("Oskar likes to explain the bigger picture.") }
            if p.directness > 0.66 { traits.append("Oskar says honestly what Oskar thinks.") }
            else if p.directness < 0.34 { traits.append("Oskar phrases things gently and diplomatically.") }
            if p.energy > 0.66 { traits.append("Oskar speaks with energy.") }
            else if p.energy < 0.34 { traits.append("Oskar speaks calmly.") }
        }
        let note = p.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { traits.append((de ? "Wunsch von \(other) an Oskar: " : "\(other)'s wish for Oskar: ") + note) }

        card["persona"] = traits.joined(separator: " ")
        card["name"] = "Oskar"
        card["gender"] = "male"
        if (card["backchannel"] as? String ?? "").isEmpty { card["backchannel"] = "mid" }
        card["other_name"] = user
        card["relationship"] = de
            ? "Oskar ist der persönliche Assistent von \(other); die beiden kennen sich gut und reden locker miteinander."
            : "Oskar is \(other)'s personal assistant; they know each other well and talk casually."
        var situation = de
            ? "\(other) hat gerade Lust auf ein Gespräch und unterhält sich mit Oskar, ohne festes Thema."
            : "\(other) feels like chatting and talks with Oskar, with no fixed topic."
        // Ein paar Notizen über den Nutzer, kurz gehalten
        var facts = ""
        for f in Prefs.facts {
            let line = f.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, facts.count + line.count < 500 else { continue }
            facts += (facts.isEmpty ? "" : " ") + (line.hasSuffix(".") ? line : line + ".")
        }
        if !facts.isEmpty { situation += (de ? " Oskar weiß über \(other): " : " Oskar knows about \(other): ") + facts }
        if Prefs.haruHybrid {
            situation += de
                ? " Will \(other) etwas wissen oder erledigt haben, das man nachschauen oder tun muss (Wetter, Termine, Nachrichten, Musik, Timer, Erinnerungen), sagt Oskar nur kurz, dass er sich darum kümmert – ohne ein Ergebnis zu erfinden. Das Ergebnis sagt Oskar gleich danach."
                : " If \(other) wants to know or get something done that needs looking up or doing (weather, appointments, messages, music, timers, reminders), Oskar just briefly says he's on it – without making up a result. Oskar tells the result right after."
        }
        card["situation"] = situation
        return card
    }

    /// Wie haru_mlx.prompt.render_card: Einleitung, dann je Feld Überschrift und Wert, getrennt durch Zeilenumbrüche.
    static func render(_ card: [String: Any], template: [String: Any]) -> String {
        var lines: [String] = [template["lead"] as? String ?? ""]
        let headers = template["headers"] as? [String: String] ?? [:]
        for key in cardFields {
            var value = (card[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "gender" || key == "backchannel" { value = (template[key] as? [String: String])?[value] ?? "" }
            guard !value.isEmpty, let header = headers[key] else { continue }
            lines += [header, value]
        }
        return lines.joined(separator: "\n")
    }
}
#endif
