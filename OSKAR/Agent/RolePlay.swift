import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Simulationsmodus: OSKAR spielt eine Rolle (Vorstellungsgespräch, Prüfung, schwieriges Gespräch,
/// Sprachpraxis …), damit der Nutzer üben kann – und gibt am Ende Feedback.
/// Eigener Verlauf, keine Werkzeuge: In der Simulation wird nichts ausgeführt, nichts verschickt.
@MainActor
final class RolePlay {
    /// Vorgefertigte Übungen.
    struct Preset: Identifiable, Hashable {
        let id: String
        let title: String
        let symbol: String
        let scenario: String
        let language: String
    }

    static let presets: [Preset] = [
        .init(id: "interview", title: "Vorstellungsgespräch", symbol: "person.crop.rectangle",
              scenario: "Ein Vorstellungsgespräch. Du bist die Personalerin bzw. Teamleitung eines Unternehmens und führst ein realistisches Bewerbungsgespräch mit typischen und auch unangenehmen Fragen (Stärken/Schwächen, Lücken, Gehalt, Motivation). Frag zu Beginn kurz, auf welche Stelle sich der Nutzer bewirbt.",
              language: "de-DE"),
        .init(id: "exam", title: "Mündliche Prüfung", symbol: "graduationcap",
              scenario: "Eine mündliche Prüfung an der Uni. Du bist Prüferin oder Prüfer. Frag zu Beginn nach dem Fach und den Themen, dann prüfe fair, aber gründlich mit Nachfragen, wenn Antworten oberflächlich sind.",
              language: "de-DE"),
        .init(id: "salary", title: "Gehaltsverhandlung", symbol: "eurosign.circle",
              scenario: "Eine Gehaltsverhandlung. Du bist die Vorgesetzte bzw. der Vorgesetzte, freundlich, aber budgetbewusst, und gibst nicht sofort nach. Frag zu Beginn kurz nach der Position und dem Wunsch.",
              language: "de-DE"),
        .init(id: "conflict", title: "Schwieriges Gespräch", symbol: "bubble.left.and.exclamationmark.bubble.right",
              scenario: "Ein schwieriges Gespräch, z. B. Kritik ansprechen, einen Konflikt klären oder Nein sagen. Frag zu Beginn, mit wem das Gespräch ist und worum es geht, dann spiel diese Person realistisch – mit echten Einwänden und Emotionen.",
              language: "de-DE"),
        .init(id: "english", title: "Englisch sprechen", symbol: "globe.europe.africa",
              scenario: "Casual English conversation practice. You are a friendly native speaker meeting the user at a café. Keep it natural, ask follow-up questions, and gently use correct phrasing yourself when the user makes mistakes – without lecturing.",
              language: "en-US"),
        .init(id: "pitch", title: "Präsentation / Pitch", symbol: "chart.bar.doc.horizontal",
              scenario: "Ein Pitch vor kritischem Publikum. Du bist Investorin bzw. Jury. Lass den Nutzer zuerst vortragen, dann stell kritische Fragen zu Problem, Markt, Geschäftsmodell und Zahlen.",
              language: "de-DE"),
    ]

    let title: String
    let scenario: String
    /// Sprache für Spracherkennung und Antworten (z. B. „en-US“ beim Englisch-Üben).
    let language: String
    private(set) var turns: [(user: Bool, text: String)] = []
    private var backends: [Backend]
    private var localSession: AnyObject?

    init(title: String, scenario: String, language: String) throws {
        self.title = title
        self.scenario = scenario
        self.language = language
        self.backends = try Assistant.plan()
    }

    /// Erkennt „Lass uns ein Vorstellungsgespräch üben“, „Simuliere …“, „Rollenspiel …“ und baut daraus die Übung.
    static func match(_ text: String) -> (title: String, scenario: String, language: String)? {
        let t = text.lowercased()
        let start = #"\b(simulier\w*|simulation|rollenspiel\w*|role ?play|üb(e|en)\b|übung|trainier\w*|probe\w*|practi[cs]e|lass uns .*(spielen|üben|durchspielen|proben))\b"#
        guard t.range(of: start, options: .regularExpression) != nil else { return nil }
        // Nur, wenn es um ein Gespräch/eine Situation geht – nicht „übe Gitarre“
        let about = #"(gespräch|interview|prüfung|verhandlung|pitch|präsentation|rollenspiel|role ?play|simulation|simulier|unterhaltung|conversation|englisch|english|französisch|spanisch|kunde|kundin|chef|chefin|telefonat|konflikt|streit|date|vortrag)"#
        guard t.range(of: about, options: .regularExpression) != nil else { return nil }
        if let p = presets.first(where: { preset in
            let keys: [String: [String]] = ["interview": ["vorstellungsgespräch", "bewerbungsgespräch", "interview"],
                                            "exam": ["prüfung"], "salary": ["gehalt"], "conflict": ["konflikt", "streit", "schwierige"],
                                            "english": ["englisch", "english"], "pitch": ["pitch", "präsentation", "vortrag"]]
            return (keys[preset.id] ?? []).contains { t.contains($0) }
        }) {
            // Eigene Details des Nutzers bleiben erhalten
            return (p.title, p.scenario + "\nWunsch des Nutzers: " + text, p.language)
        }
        let english = t.contains("english") || t.contains("englisch")
        return ("Simulation", "Vom Nutzer gewünschte Übung: " + text, english ? "en-US" : Prefs.language)
    }

    private var system: String {
        let english = language.hasPrefix("en")
        return """
        Du leitest eine Übungs-Simulation (Rollenspiel), damit der Nutzer für eine echte Situation üben kann.
        Szenario: \(scenario)
        Regeln:
        - Bleib durchgehend in deiner Rolle und sprich als diese Person, nicht als Assistent. Kein Erzähler, keine Regieanweisungen, \
        keine Sternchen, kein Markdown.
        - Antworte kurz und natürlich gesprochen: meist 1 bis 3 Sätze, wie im echten Gespräch. Stell immer wieder Fragen, \
        reagier auf das, was der Nutzer sagt, und sei so realistisch wie die echte Situation (auch mal kritisch oder skeptisch).
        - Ein echtes Gespräch ist ein Hin und Her: Wenn der Nutzer abschweift oder ausweicht, hak nach, statt alles hinzunehmen.
        - Bewerte den Nutzer während der Simulation nicht. Das Feedback kommt erst am Ende.
        - Sagt der Nutzer „Tipp“ oder „Hilfe“, gib außerhalb der Rolle einen einzigen kurzen Hinweis, beginnend mit „Tipp:“, \
        und spiel dann weiter.
        - Erfinde für deine Rolle passende Details (Firmenname, Fragen), aber behaupte nichts über das echte Leben des Nutzers.
        Sprache: \(english ? "Englisch" : "Deutsch"), auch wenn das Szenario in einer anderen Sprache beschrieben ist.
        """
    }

    /// Eröffnung: die Rolle beginnt das Gespräch.
    func open() async throws -> String {
        let first = language.hasPrefix("en") ? "(The simulation starts now. Begin the conversation in your role.)"
                                             : "(Die Simulation beginnt jetzt. Eröffne das Gespräch in deiner Rolle.)"
        let reply = try await respond(to: first, hidden: true)
        return reply
    }

    /// Antwort der Rolle auf das, was der Nutzer gesagt hat.
    /// `cutIn`: Der Nutzer hat sehr lange geredet – die Rolle hakt jetzt ein, wie es ein echtes Gegenüber täte.
    func reply(to text: String, cutIn: Bool = false) async throws -> String {
        let note = language.hasPrefix("en")
            ? "(Stage note, not from the user: they have been talking for a long time. Cut in politely but firmly, as your role would in real life, and steer back to the point.)"
            : "(Hinweis, nicht vom Nutzer: Er redet schon sehr lange. Hak jetzt höflich, aber bestimmt ein, wie es deine Rolle in echt täte, und lenk zurück zum Punkt.)"
        return try await respond(to: text, hidden: false, note: cutIn ? note : nil)
    }

    /// Feedback zum ganzen Gespräch (außerhalb der Rolle).
    func feedback() async throws -> String {
        let english = language.hasPrefix("en")
        let transcript = turns.map { ($0.user ? "NUTZER (wird bewertet): " : "Gesprächspartner (gespielte Rolle, nicht bewerten): ") + $0.text }.joined(separator: "\n")
        guard turns.contains(where: \.user) else {
            return english ? "We didn't really get started, so there's nothing to give feedback on yet." : "Wir sind noch gar nicht richtig ins Gespräch gekommen – da gibt es noch nichts zu bewerten."
        }
        // Harte Befunde selbst feststellen – kleine Modelle beschönigen sonst gern
        let userLines = turns.filter(\.user).map(\.text)
        let rude = Self.rudeWords(in: userLines)
        let avgWords = userLines.map { $0.split(separator: " ").count }.reduce(0, +) / max(1, userLines.count)
        var cap = 10
        var findings: [String] = []
        if !rude.isEmpty {
            cap = 2
            findings.append("Der Nutzer war beleidigend oder abwertend (\(rude.map { "„\($0)“" }.joined(separator: ", "))). Das ist in dieser Situation ein schwerer Fehler, der ein echtes Gespräch scheitern ließe. Benenne das direkt und deutlich als Hauptproblem – nicht als „emotionalen Einstieg“ oder „Engagement“ beschönigen.")
        }
        if avgWords < 6 {
            cap = min(cap, 4)
            findings.append("Die Antworten des Nutzers waren sehr knapp (im Schnitt \(avgWords) Wörter) – zu wenig Begründung und Inhalt.")
        }
        let prompt = """
        Die Übungs-Simulation ist beendet. Szenario: \(scenario)
        Verlauf:
        \(transcript)

        Bewerte ausschließlich die Zeilen, die mit „NUTZER“ beginnen – Fragen und Aussagen des Gesprächspartners stammen \
        nicht vom Nutzer. Du bist ein strenger, ehrlicher Coach: kein Schönreden, kein Lob für Dinge, die nicht gut waren. \
        Wenn nichts gut war, sag das. Fang mit dem wichtigsten Problem an.
        \(findings.isEmpty ? "" : "Bereits festgestellt: " + findings.joined(separator: " "))
        Notenskala (streng anwenden): 9–10 souverän wie ein Profi; 7–8 gut mit kleinen Schwächen; 5–6 durchschnittlich mit \
        deutlichen Schwächen; 3–4 schwach, das Gespräch würde eher scheitern; 1–2 respektlos, beleidigend oder völlig am Ziel vorbei.\
        \(cap < 10 ? " Die Note darf hier höchstens \(cap) sein." : "")
        Form: gesprochen, ganze Sätze, ohne Aufzählungszeichen, ohne Markdown, höchstens 140 Wörter. Inhalt: das Hauptproblem, \
        die zwei wichtigsten Verbesserungen mit je einer konkreten besseren Formulierung\(english ? ", auffällige Sprachfehler mit Korrektur" : ""), \
        was gut war (nur wenn es wirklich etwas gab), und als letzter Satz genau: „Note: X von 10.“
        Sprache: \(english ? "Englisch" : "Deutsch").
        """
        var text = try await oneShot(prompt)
        // Note notfalls hart begrenzen
        if let r = text.range(of: #"(\d{1,2})\s*(von|/|out of)\s*10"#, options: [.regularExpression, .backwards]) {
            let found = String(text[r])
            if let n = Int(found.prefix { $0.isNumber }), n > cap {
                text.replaceSubrange(r, with: "\(cap) \(english ? "out of" : "von") 10")
            }
        } else if cap < 10 {
            text += english ? " Score: \(cap) out of 10." : " Note: \(cap) von 10."
        }
        return text
    }

    /// Beleidigende oder abwertende Wörter in den Antworten des Nutzers.
    static func rudeWords(in lines: [String]) -> [String] {
        let pattern = #"(?i)\b(schei(ß|ss)\w*|\w*schei(ß|ss)\w*|dumm\w*|idiot\w*|blöd\w*|bescheuert\w*|vollidiot\w*|depp\w*|trottel\w*|arsch\w*|wichser|fresse|halt'?s maul|halt die klappe|verpiss\w*|kacke|beschissen\w*|behindert|fuck\w*|shit\w*|stupid|idiots?|moron\w*|shut up|dumbass)\b"#
        var hits: [String] = []
        for l in lines {
            var rest = l[...]
            while let r = rest.range(of: pattern, options: .regularExpression) {
                let w = String(rest[r])
                if !hits.contains(where: { $0.lowercased() == w.lowercased() }) { hits.append(w) }
                rest = rest[r.upperBound...]
            }
        }
        return hits
    }

    // MARK: Modelle

    private func respond(to original: String, hidden: Bool, note: String? = nil) async throws -> String {
        // Hinweise nur ans Modell, nicht in den Verlauf (der wird später bewertet)
        let text = note.map { original + "\n\n" + $0 } ?? original
        var lastError: Error?
        for backend in backends {
            do {
                let answer: String
                switch backend {
                case .claude: answer = try await viaClaude(text)
                case .kit: answer = try await KitToolboxAgent.chat(system: system, messages: openAIHistory(plus: text))
                case .local:
                    guard #available(iOS 26.0, macOS 26.0, *) else { continue }
                    #if canImport(FoundationModels)
                    answer = try await viaLocal(text)
                    #else
                    continue
                    #endif
                }
                let clean = Self.clean(answer)
                guard !clean.isEmpty else { continue }
                if !hidden { turns.append((true, original)) }
                turns.append((false, clean))
                // Funktionierendes Modell für den Rest der Simulation festhalten (gleiche Stimme der Rolle)
                backends = [backend]
                return clean
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "OSKAR", code: 40, userInfo: [NSLocalizedDescriptionKey: "Kein Modell für die Simulation verfügbar."])
    }

    private func oneShot(_ prompt: String) async throws -> String {
        var lastError: Error?
        // Für die Auswertung lieber ein stärkeres Modell – das kleine lokale bewertet zu milde
        let stronger: [Backend] = [!Keychain.get("anthropicKey").isEmpty ? .claude : nil, KitToolboxAgent.isConfigured ? .kit : nil].compactMap { $0 }
        let order = stronger + ((try? Assistant.plan()) ?? backends).filter { !stronger.contains($0) }
        for backend in order {
            do {
                switch backend {
                case .claude:
                    var client = ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: Prefs.model)
                    client.effort = "low"
                    let r = try await client.send(system: "Du bist ein erfahrener, freundlicher Kommunikations-Coach.",
                                                  messages: [["role": "user", "content": .string(prompt)]], maxTokens: 2000)
                    return Self.clean(ClaudeClient.text(of: r))
                case .kit:
                    return Self.clean(try await KitToolboxAgent.chat(system: "Du bist ein erfahrener, freundlicher Kommunikations-Coach.",
                                                                     messages: [["role": "user", "content": .string(prompt)]]))
                case .local:
                    guard #available(iOS 26.0, macOS 26.0, *) else { continue }
                    #if canImport(FoundationModels)
                    let s = LanguageModelSession(instructions: "Du bist ein erfahrener, freundlicher Kommunikations-Coach.")
                    return Self.clean(try await s.respond(to: prompt).content)
                    #else
                    continue
                    #endif
                }
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "OSKAR", code: 40, userInfo: [NSLocalizedDescriptionKey: "Kein Modell für das Feedback verfügbar."])
    }

    private func openAIHistory(plus text: String) -> [JSON] {
        var msgs: [JSON] = turns.map { ["role": .string($0.user ? "user" : "assistant"), "content": .string($0.text)] }
        // Die Eröffnung braucht eine Nutzernachricht davor
        if let first = msgs.first, first["role"]?.string == "assistant" {
            msgs.insert(["role": "user", "content": .string(language.hasPrefix("en") ? "(Start.)" : "(Start.)")], at: 0)
        }
        msgs.append(["role": "user", "content": .string(text)])
        return msgs
    }

    private func viaClaude(_ text: String) async throws -> String {
        var client = ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: Prefs.model)
        client.effort = "low" // flüssiges Gespräch ist wichtiger als langes Nachdenken
        let r = try await client.send(system: system, messages: openAIHistory(plus: text), maxTokens: 1500)
        return ClaudeClient.text(of: r)
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private func viaLocal(_ text: String) async throws -> String {
        // Eine Sitzung für die ganze Simulation – sie behält den Verlauf selbst
        let session = (localSession as? LanguageModelSession) ?? LanguageModelSession(instructions: system)
        localSession = session
        return try await session.respond(to: text, options: GenerationOptions(temperature: 0.7)).content
    }
    #endif

    /// Regieanweisungen, Sprecher-Präfixe und Markdown entfernen – es wird vorgelesen.
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\*[^*\n]{1,80}\*"#, with: "", options: .regularExpression)       // *lächelt*
            .replacingOccurrences(of: #"\([^)\n]{1,60}(lächelt|nickt|pause|seufzt|smiles|nods|laughs)[^)\n]{0,40}\)"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"(?m)^\s*(Rolle|Role|Interviewer\w*|Prüfer\w*|Personaler\w*|Assistant|OSKAR)\s*:\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "#", with: "")
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return t
    }
}
