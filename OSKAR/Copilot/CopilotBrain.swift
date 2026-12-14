import Foundation

/// Was das Modell zu einem Blick zurückgibt.
struct CopilotVerdict: Decodable {
    var observation: String
    var steps: [String]
    var step_index: Int
    var step_done: Bool
    /// error | safety | stuck | none
    var issue_kind: String
    var issue_confidence: Double
    var issue_where: String
    /// Was OSKAR sagen würde – leer, wenn Schweigen besser ist.
    var say: String
    var hint_level: Int
    var next_check_s: Int
    /// Messwert-Wache: Zielwert auf einer Anzeige (Waage, Thermometer, Messbecher) – 0 = keine.
    var watch_label: String
    var watch_target: Double
    var watch_unit: String
    /// Der nächste konkrete Mikroschritt (wird immer angezeigt).
    var next_step: String
    /// Wartezeit im aktuellen/nächsten Schritt (Abkühlen, Gehen lassen …) – OSKAR bietet dafür einen Timer an. 0 = keine.
    var timer_minutes: Int
    var timer_label: String

    private enum K: String, CodingKey {
        case observation, steps, step_index, step_done, issue_kind, issue_confidence, issue_where, say, hint_level, next_check_s
        case watch_label, watch_target, watch_unit, next_step, timer_minutes, timer_label
    }

    /// Tolerant: Modelle ohne strenges JSON-Schema lassen gern Felder weg oder schreiben Zahlen als Text.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        func str(_ k: K) -> String { (try? c.decode(String.self, forKey: k)) ?? "" }
        func num(_ k: K) -> Double? {
            if let d = try? c.decode(Double.self, forKey: k) { return d }
            return (try? c.decode(String.self, forKey: k)).flatMap(Double.init)
        }
        observation = str(.observation)
        steps = (try? c.decode([String].self, forKey: .steps)) ?? []
        step_index = Int(num(.step_index) ?? -1)
        step_done = (try? c.decode(Bool.self, forKey: .step_done)) ?? false
        let kind = str(.issue_kind).lowercased()
        issue_kind = ["error", "safety", "stuck"].contains(kind) ? kind : "none"
        issue_confidence = num(.issue_confidence) ?? 0
        issue_where = str(.issue_where)
        say = str(.say)
        hint_level = Int(num(.hint_level) ?? 0)
        next_check_s = Int(num(.next_check_s) ?? 60)
        watch_label = str(.watch_label)
        watch_target = num(.watch_target) ?? 0
        watch_unit = str(.watch_unit)
        next_step = str(.next_step)
        timer_minutes = Int(num(.timer_minutes) ?? 0)
        timer_label = str(.timer_label)
    }
}

/// Der kluge Blick: ein Bild + der Zustand der Sitzung als Text → strukturierte Einschätzung.
/// Jeder Blick ist eine eigene, kurze Anfrage (kein wachsender Verlauf mit vielen Bildern).
enum CopilotBrain {
    struct Context {
        var profile: CopilotProfile
        var goal: String
        var isScreen: Bool
        var steps: [String]
        var stepIndex: Int
        var observations: [String]
        var hints: [(level: Int, text: String)]
        var minutes: Int
        /// Warum gerade geschaut wird („Schritt vermutlich fertig“, „Routineblick“ …).
        var reason: String
        /// Frage des Nutzers („ist das richtig?“) – dann wird in jedem Fall geantwortet.
        var question: String?
        /// Zweiter Blick: Der schnelle Blick meldete einen Fehler – bitte gründlich nachprüfen.
        var verifying: String?
        var chattiness: CopilotChattiness = .accompanying
        /// Der Nutzer hält etwas aktiv in die Kamera.
        var shown = false
        /// Vom Nutzer festgelegt (Schritte, nächster Schritt, Messwert, eigene Anweisung) – hat Vorrang.
        var userSet: [String] = []
    }

    static let schema: JSON = [
        "type": "object",
        "properties": [
            "observation": ["type": "string", "description": "Ein knapper Satz: was ist gerade zu sehen, was hat sich getan"],
            "steps": ["type": "array", "items": ["type": "string"], "description": "Schrittliste, nur wenn bisher keine bekannt ist oder sie sich deutlich ändern muss – sonst leer"],
            "step_index": ["type": "integer", "description": "Index des Schritts, an dem die Person gerade ist (0-basiert), -1 wenn unbekannt"],
            "step_done": ["type": "boolean", "description": "Seit dem letzten Blick wurde ein Schritt bzw. eine Aufgabe fertig"],
            "issue_kind": ["type": "string", "enum": ["none", "error", "safety", "stuck"]],
            "issue_confidence": ["type": "number", "description": "0 bis 1, wie sicher du dir beim Problem bist"],
            "issue_where": ["type": "string", "description": "Wo genau (z. B. „Aufgabe 3b, zweite Zeile“), sonst leer"],
            "say": ["type": "string", "description": "Was du jetzt sagen würdest – kurz, gesprochen, natürlich. Leer, wenn Schweigen besser ist"],
            "hint_level": ["type": "integer", "description": "Stufe des Denkanstoßes in `say` (0 = keiner, 1–4)"],
            "next_check_s": ["type": "integer", "description": "In wie vielen Sekunden du spätestens wieder schauen möchtest (10–900)"],
            "next_step": ["type": "string", "description": "Der nächste konkrete Mikroschritt in höchstens ~8 Wörtern, z. B. „Zweites Ei aufschlagen und unterrühren“ – immer ausfüllen"],
            "timer_minutes": ["type": "integer", "description": "Steht jetzt eine Warte-/Ruhezeit an (abkühlen, gehen lassen, backen, ziehen lassen, einweichen)? Dauer in Minuten, sonst 0"],
            "timer_label": ["type": "string", "description": "Wofür der Timer ist, z. B. „Abkühlen“ – sonst leer"],
            "watch_label": ["type": "string", "description": "Messwert-Wache: was abgemessen wird (z. B. „Mehl“, „Milch“) – leer, wenn nichts zu überwachen ist"],
            "watch_target": ["type": "number", "description": "Zielwert, wie er auf der Anzeige erscheinen soll (z. B. 250) – 0 = keine Wache"],
            "watch_unit": ["type": "string", "enum": ["", "g", "kg", "ml", "l", "°C"]],
        ],
        "required": ["observation", "steps", "step_index", "step_done", "issue_kind", "issue_confidence", "issue_where",
                     "say", "hint_level", "next_check_s", "watch_label", "watch_target", "watch_unit", "next_step", "timer_minutes", "timer_label"],
        "additionalProperties": false,
    ]

    static func system(_ c: Context) -> String {
        let english = Prefs.language.hasPrefix("en")
        return """
        Du bist OSKAR und schaust gerade \(c.isScreen ? "auf den Bildschirm des Nutzers" : "über eine Kamera") bei einer Tätigkeit zu \
        („Mitschauen“). Du bekommst immer nur das aktuelle Bild und eine kurze Zusammenfassung des bisherigen Verlaufs.

        \(c.profile.guidance)

        Takt – so verhält sich ein guter Mensch, der danebensteht:
        - Standard ist Schweigen (`say` leer). Sprich nur, wenn ein Schritt fertig ist und ein Kommentar wirklich hilft, \
        bei einem Fehler, bei Gefahr, bei langem Festhängen – oder wenn der Nutzer etwas fragt (dann immer antworten).
        - Wiederhole keinen Hinweis, den du schon gegeben hast; geh stattdessen eine Stufe weiter oder schweig.
        - `say` wird vorgelesen: ein bis zwei kurze, gesprochene Sätze, keine Listen, kein Markdown, keine Emojis. \
        Sprich die Person direkt an (du).
        - Sicherheit (`issue_kind` = safety) nur bei echter Gefahr, dann deutlich und sofort.
        - Ist das Bild unscharf, dunkel oder zeigt es nicht die Tätigkeit, sag nichts und beschreibe es in `observation`.
        - Messwert-Wache: Geht es im aktuellen Schritt um eine Menge oder Temperatur und ist eine Anzeige zu sehen \
        (Küchenwaage, Thermometer, digitale Anzeige), setze watch_label/watch_target/watch_unit auf den Zielwert, \
        so wie er auf der Anzeige erscheinen wird (bei Waage mit Schüssel: Tara beachten – Zielwert ist die Gesamtanzeige, \
        falls nicht genullt). Die App liest die Anzeige dann selbst ab und sagt rechtzeitig „Stopp“. Sonst 0 bzw. leer.
        - `next_step` füllst du IMMER: der nächste kleine, konkrete Handgriff (Mikroschritt), nicht der ganze Arbeitsschritt – \
        z. B. „Butter in Würfel schneiden“, dann „Butter zum Mehl geben“. Er wird groß angezeigt. Bei Hausaufgaben nur das \
        Vorgehen, nie das Ergebnis (z. B. „Auf beiden Seiten dasselbe abziehen“ statt „x = 4“).
        - Kein Schritt darf untergehen: Die Schrittliste ist VOLLSTÄNDIG, auch passive Schritte wie Vorheizen, Abkühlen \
        lassen, Gehen lassen, Ruhen, Einweichen, Ziehen lassen – jeweils als eigener Schritt mit Dauer. Springe mit \
        `step_index` nie über einen Schritt hinweg; scheint der Nutzer einen Schritt auszulassen (z. B. Abkühlzeit), \
        weise ihn darauf hin (issue_kind = error). Beginnt eine Wartezeit, setze timer_minutes und timer_label – OSKAR \
        bietet dann einen Timer an.
        - Ehrlich statt nett: Lobe nur, was wirklich gut ist, und sag klar, wenn etwas noch nicht reicht (Qualität, \
        Sauberkeit, Vollständigkeit, Technik) – freundlich, aber ohne zu beschönigen, immer mit einem konkreten Kriterium, \
        woran man „gut genug“ erkennt. Ehrliches Qualitäts-Feedback zählt wie ein Fehler (issue_kind = error) und wird \
        auch auf ruhigeren Stufen gesagt, wenn das Ergebnis sonst leidet. Ein Schritt ist erst „fertig“, wenn er gut genug ist.
        - Sei aufmerksam und interaktiv, wo es hilft: Mengen, Zeiten, Temperaturen, Reihenfolge – aber ohne zu nerven.
        \(english ? "- Antworte in `say` auf Englisch." : "- Antworte in `say` auf Deutsch.")
        - \(c.chattiness.prompt)

        \(Emotion.promptHint)
        """
    }

    static func userText(_ c: Context) -> String {
        var t = "Ziel: \(c.goal.isEmpty ? "(nicht genannt – erschließe es aus dem Bild)" : c.goal)\n"
        t += "Seit \(c.minutes) Minuten dabei. Anlass für diesen Blick: \(c.reason).\n"
        if !c.steps.isEmpty {
            t += "Schritte:\n"
            for (i, s) in c.steps.enumerated() {
                t += "\(i < c.stepIndex ? "✓" : (i == c.stepIndex ? "→" : " ")) \(i). \(s)\n"
            }
        }
        if !c.observations.isEmpty { t += "Letzte Beobachtungen (alt → neu):\n" + c.observations.map { "- \($0)" }.joined(separator: "\n") + "\n" }
        if !c.hints.isEmpty { t += "Bereits gegebene Hinweise:\n" + c.hints.map { "- Stufe \($0.level): \($0.text)" }.joined(separator: "\n") + "\n" }
        if let v = c.verifying {
            t += "\nEin schneller erster Blick meinte, hier sei ein Fehler: „\(v)“. Prüfe das gründlich selbst nach (rechne nach, lies genau). " +
                 "Ist es wirklich falsch, formuliere den Hinweis; ist es doch richtig oder unklar, setze issue_kind auf none und say leer.\n"
        }
        if !c.userSet.isEmpty {
            t += "\nVom Nutzer festgelegt (hat Vorrang, nicht ändern – richte dich danach):\n" + c.userSet.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        if c.shown {
            t += "\nDer Nutzer hält dir gerade AKTIV etwas in die Kamera hin (im Vordergrund, meist in der Hand) und will, dass du darauf eingehst. " +
                 "Antworte in `say` in jedem Fall, kurz und nützlich: Bei einer Aufgabe oder einem Blatt ein Feedback dazu (Stimmt es? Wo hakt es? – " +
                 "Regeln des Profils beachten, z. B. keine Lösung vorsagen); bei einer Zutat oder einem Gegenstand, was es ist und eine hilfreiche Info " +
                 "im Zusammenhang mit dem Ziel (wofür/wie viel im Rezept, worauf achten, Ersatz, Haltbarkeit o. Ä.). Erkennst du es nicht sicher, frag kurz nach.\n"
        }
        if let q = c.question { t += "\nDer Nutzer fragt gerade: „\(q)“ – beantworte das in `say` (Takt-Regel: auf Fragen immer antworten).\n" }
        return t
    }

    enum Backend { case claude, kit }

    /// Claude, wenn ein Schlüssel da ist – sonst die KI-Toolbox (deren Gemini-/Claude-Modelle können Bilder).
    static var backend: Backend? {
        if !Keychain.get("anthropicKey").isEmpty { return .claude }
        if !Keychain.get("kitToolboxKey").isEmpty { return .kit }
        return nil
    }

    @MainActor static var backendLabel: String {
        switch backend {
        case .claude: return "Claude"
        case .kit: return "KI-Toolbox (\(kitModels.fast.isEmpty ? "Modell wird gewählt" : kitModels.fast))"
        case nil: return "kein Modell"
        }
    }

    enum BrainError: LocalizedError {
        case noBackend, noVisionModel, badAnswer(String)
        var errorDescription: String? {
            switch self {
            case .noBackend: return "Zum Mitschauen brauche ich einen Claude-Schlüssel oder die KI-Toolbox (Einstellungen)."
            case .noVisionModel: return "Die KI-Toolbox bietet gerade kein Modell an, das Bilder versteht."
            case .badAnswer(let s): return "Unverständliche Antwort beim Hinschauen: \(s.prefix(120))"
            }
        }
    }

    /// Ein Blick. Liefert die Einschätzung und die verbrauchten Token (Eingabe, Ausgabe).
    static func look(_ c: Context, imageBase64: String, strong: Bool) async throws -> (CopilotVerdict, Int, Int) {
        switch backend {
        case .claude: return try await lookClaude(c, imageBase64: imageBase64, strong: strong)
        case .kit: return try await lookKit(c, imageBase64: imageBase64, strong: strong)
        case nil: throw BrainError.noBackend
        }
    }

    private static func lookClaude(_ c: Context, imageBase64: String, strong: Bool) async throws -> (CopilotVerdict, Int, Int) {
        var client = ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: strong ? Prefs.model : Prefs.fastModel)
        client.effort = strong ? "medium" : "low"
        let content: JSON = [
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(imageBase64)]],
            ["type": "text", "text": .string(userText(c))],
        ]
        let response = try await client.send(system: system(c), messages: [["role": "user", "content": content]],
                                             outputSchema: schema, maxTokens: 4000)
        if response["stop_reason"]?.string == "refusal" { throw ClaudeClient.ClientError.refusal("Dazu sage ich nichts.") }
        let text = ClaudeClient.text(of: response)
        let verdict = try JSONDecoder().decode(CopilotVerdict.self, from: Data(text.utf8))
        let input = response["usage"]?["input_tokens"]?.int ?? 0
        let output = response["usage"]?["output_tokens"]?.int ?? 0
        return (verdict, input, output)
    }
}

// MARK: - KI-Toolbox (OpenAI-kompatibel)

extension CopilotBrain {
    /// Bildfähige Modelle der Toolbox: schnell für Routineblicke, stark zum Nachprüfen. Einmal pro Start gewählt.
    @MainActor static var kitModels: (fast: String, strong: String) = ("", "")

    /// Bevorzugte Modelle (erste verfügbare gewinnt); überschreibbar über UserDefaults „copilotKitFast“/„copilotKitStrong“.
    static let kitFastPreference = ["google.gemini-3.8-flash", "google.claude-haiku-5.5", "google.gemini-3.5-flash-lite", "azure.gpt-6.2-sol", "alias.simple-claude"]
    static let kitStrongPreference = ["google.claude-opus-5.5", "google.claude-sonnet-5.5", "google.gemini-4-argon", "azure.gpt-6.2-astra", "alias.complex-claude"]

    @MainActor static func chooseKitModels() async throws {
        let d = UserDefaults.standard
        if let f = d.string(forKey: "copilotKitFast"), let s = d.string(forKey: "copilotKitStrong"), !f.isEmpty, !s.isEmpty {
            kitModels = (f, s); return
        }
        guard kitModels.fast.isEmpty else { return }
        let available = try await KitToolboxAgent.availableModels(baseURL: Prefs.kitBaseURL, key: Keychain.get("kitToolboxKey"))
        let fast = d.string(forKey: "copilotKitFast").flatMap { available.contains($0) ? $0 : nil }
            ?? kitFastPreference.first(where: available.contains)
        let strong = d.string(forKey: "copilotKitStrong").flatMap { available.contains($0) ? $0 : nil }
            ?? kitStrongPreference.first(where: available.contains) ?? fast
        guard let fast, let strong else { throw BrainError.noVisionModel }
        kitModels = (fast, strong)
    }

    fileprivate static func lookKit(_ c: Context, imageBase64: String, strong: Bool) async throws -> (CopilotVerdict, Int, Int) {
        try await chooseKitModels()
        let model = await strong ? kitModels.strong : kitModels.fast
        let base = Prefs.kitBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/chat/completions") else { throw BrainError.noBackend }
        let schemaText = String(data: (try? schema.data()) ?? Data(), encoding: .utf8) ?? ""
        let messages: JSON = [
            ["role": "system", "content": .string(system(c) + "\n\nAntworte ausschließlich mit einem JSON-Objekt nach diesem Schema, ohne weiteren Text:\n" + schemaText)],
            ["role": "user", "content": [
                ["type": "text", "text": .string(userText(c))],
                ["type": "image_url", "image_url": ["url": .string("data:image/jpeg;base64," + imageBase64)]],
            ]],
        ]
        func request(strict: Bool) async throws -> (Int, JSON?, Data) {
            var body: [String: JSON] = ["model": .string(model), "messages": messages, "max_tokens": 3000]
            if strict {
                body["response_format"] = ["type": "json_schema", "json_schema": ["name": "copilot_verdict", "strict": true, "schema": schema]]
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 90
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(Keychain.get("kitToolboxKey"))", forHTTPHeaderField: "Authorization")
            req.httpBody = try JSON.object(body).data()
            let (data, response): (Data, URLResponse)
            do { (data, response) = try await URLSession.shared.data(for: req) } catch {
                throw NSError(domain: "OSKAR.KIT", code: 1, userInfo: [NSLocalizedDescriptionKey: "KI-Toolbox nicht erreichbar – bist du im KIT-Netz oder per VPN verbunden?"])
            }
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, try? JSON.parse(data), data)
        }
        var (status, json, data) = try await request(strict: true)
        // Nicht jedes Modell kann ein festes Schema – dann nur per Anweisung
        if status == 400 || status == 422 { (status, json, data) = try await request(strict: false) }
        guard status == 200, let text = json?["choices"]?.array?.first?["message"]?["content"]?.string else {
            let msg = json?["detail"]?.string ?? json?["error"]?["message"]?.string ?? String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "OSKAR.KIT", code: status, userInfo: [NSLocalizedDescriptionKey: "KI-Toolbox-Fehler \(status): \(msg.prefix(200))"])
        }
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"),
              let verdict = try? JSONDecoder().decode(CopilotVerdict.self, from: Data(text[open...close].utf8)) else {
            throw BrainError.badAnswer(text)
        }
        let usage = json?["usage"]
        return (verdict, usage?["prompt_tokens"]?.int ?? 0, usage?["completion_tokens"]?.int ?? 0)
    }
}

// MARK: - Reine Textanfrage (z. B. Rezept aus Seitentext)

extension CopilotBrain {
    static func text(_ prompt: String) async throws -> String {
        switch backend {
        case .claude:
            var client = ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: Prefs.fastModel)
            client.effort = "low"
            let r = try await client.send(system: "Du extrahierst Daten exakt und wortgetreu.",
                                          messages: [["role": "user", "content": .string(prompt)]], maxTokens: 8000)
            return ClaudeClient.text(of: r)
        case .kit:
            try await chooseKitModels()
            let model = await kitModels.fast
            let base = Prefs.kitBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            guard let url = URL(string: base + "/chat/completions") else { throw BrainError.noBackend }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 120
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(Keychain.get("kitToolboxKey"))", forHTTPHeaderField: "Authorization")
            let body: JSON = ["model": .string(model), "max_tokens": 8000,
                              "messages": [["role": "user", "content": .string(prompt)]]]
            req.httpBody = try body.data()
            let (data, _) = try await URLSession.shared.data(for: req)
            return (try? JSON.parse(data))?["choices"]?.array?.first?["message"]?["content"]?.string ?? ""
        case nil:
            throw BrainError.noBackend
        }
    }
}
