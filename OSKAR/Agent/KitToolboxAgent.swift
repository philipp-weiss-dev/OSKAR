import Foundation

/// OSKAR über die KI-Toolbox des KIT (OpenAI-kompatible Chat-Completions-API).
/// Erreichbar nur im KIT-Netz oder per VPN. API-Key: Web-Interface → Einstellungen → Konto → „Create API Key“.
/// Funktioniert mit jedem anderen OpenAI-kompatiblen Server ebenso (Basis-URL in den Einstellungen ändern).
@MainActor
final class KitToolboxAgent {
    nonisolated static let defaultBaseURL = "https://ki-toolbox.scc.kit.edu/api/v1"
    var onStatus: ((String) -> Void)?
    /// Gesprochene Runde: Text geht satzweise hierhin, sobald er entsteht (nil = nicht streamen).
    var onSpeech: ((String) -> Void)?
    private var history: [JSON] = []
    /// Erfahrungen zur laufenden Anfrage und die Stelle ihrer Nutzernachricht. Sie stehen dort statt im System-Prompt, damit
    /// dieser gleich bleibt (Cache des Servers), und kommen nur beim Senden dazu, nicht in den Verlauf.
    private var turnLessons: (text: String, at: Int)?
    /// Eigener System-Prompt statt OSKARs (z. B. für Rollenspiele).
    private var systemOverride: String?
    private var lastActivity = Date.distantPast

    private var baseURL: String { Prefs.kitBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }
    private var key: String { Keychain.get("kitToolboxKey") }

    static var isConfigured: Bool { !Keychain.get("kitToolboxKey").isEmpty && !Personas.active.kitModel.isEmpty }

    func reset() { history.removeAll() }

    #if os(macOS)
    /// Auf dem Bildschirm Gezeigtes aus früheren Runden entfernen.
    func forgetPointed() { PointText.strip(&history) }
    #endif

    /// Kontext von einem anderen Gerät als abgeschlossene Runde (Daten, keine Anfrage).
    func adopt(context: String) {
        compactHistory()
        lastActivity = Date()   // sonst verwirft `compactHistory` ihn gleich wieder
        history.append(["role": "user", "content": .string(context)])
        history.append(["role": "assistant", "content": "Verstanden."])
    }

    /// Kleine Modelle verlieren sich in langen Verläufen und greifen alte Aufgaben wieder auf (z. B. eine Notizsuche
    /// von vorhin, obwohl jetzt nach einem Ordner gefragt ist). Darum: nach 20 Minuten Pause neu anfangen, von früheren
    /// Runden nur Frage und Antwort behalten (ohne Werkzeugaufrufe und -ergebnisse) und höchstens die letzten 4 Runden.
    private func compactHistory() {
        if Date().timeIntervalSince(lastActivity) > 20 * 60 { history.removeAll(); return }
        var kept: [JSON] = []
        // Die letzte Antwort länger behalten: „schick den fünften Entwurf ab“ braucht sie ganz
        let newest = history.lastIndex { $0["role"]?.string == "assistant" }
        for (i, m) in history.enumerated() {
            let role = m["role"]?.string
            if role == "tool" { continue }
            if role == "assistant", let calls = m["tool_calls"]?.array, !calls.isEmpty { continue }
            guard let text = m["content"]?.string, !text.isEmpty, text != OskarAgent.wrapUpNote else { continue }
            kept.append(["role": .string(role ?? "user"), "content": .string(text.hasPrefix(HandoffState.contextMark) ? text : String(text.prefix(i == newest ? 8000 : 1200)))])
        }
        kept = Array(kept.suffix(8))
        while kept.first?["role"]?.string == "assistant" { kept.removeFirst() }
        history = kept
    }

    /// Wandelt die Claude-Werkzeugdefinitionen ins OpenAI-Format um – dieselben Tools für alle Backends.
    private var tools: [JSON] {
        ToolBox.definitions
            .filter { $0["name"]?.string != "mac_screenshot" } // Bildergebnisse unterstützt die API hier nicht
            .map { t in
                ["type": "function",
                 "function": ["name": t["name"] ?? "", "description": t["description"] ?? "",
                              "parameters": t["input_schema"] ?? ["type": "object", "properties": [:]]]]
            }
    }

    func ask(_ text: String) async throws -> String {
        compactHistory()
        lastActivity = Date()
        let checkpoint = history.count
        let f = DateFormatter(); f.locale = Locale(identifier: Prefs.language); f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        let focus = history.isEmpty ? "" : " Neue Anfrage – bearbeite nur diese; frühere Nachrichten sind bloß Kontext, frühere Aufgaben sind erledigt."
        history.append(["role": "user", "content": .string("[Jetzt: \(f.string(from: Date())); \(DayContext.line()).\(focus)\(Humanity.turnNote())]\n\(text)")])
        let lessons = Lessons.promptBlock
        turnLessons = lessons.isEmpty ? nil : (lessons, checkpoint)
        defer { turnLessons = nil }
        do {
            var nudges = 0
            var planChecked = false
            var extendChecked = false
            var verifications = 0
            var held: OskarAgent.HeldAnswer?
            for round in 0...OskarAgent.stepBudget {
                try Task.checkCancellation()
                let wrapUp = round == OskarAgent.stepBudget
                if wrapUp { history.append(["role": "user", "content": .string(OskarAgent.wrapUpNote)]) }
                // Nicht mehr vorab vorlesen, sobald am Mac gehandelt wurde: dann wird das Ergebnis erst geprüft
                let speech = OskarAgent.actedOnMac || OskarAgent.actedOnWeb || ToolBox.taskResult != nil ? nil : onSpeech.map(SpeechGate.init)
                let message = try await complete(withTools: wrapUp ? false : Prefs.kitToolsEnabled, speech: speech)
                history.append(message)
                guard let calls = message["tool_calls"]?.array, !calls.isEmpty else {
                    let answer = message["content"]?.string ?? ""
                    // Nur angekündigt statt getan? Weitermachen lassen statt die Anfrage zu beenden.
                    if !wrapUp, nudges < 2, OskarAgent.isAnnouncement(answer) {
                        nudges += 1
                        history.append(["role": "user", "content": .string(OskarAgent.keepGoingNote)])
                        continue
                    }
                    // Etwas am Mac getan? Vor der Antwort einmal prüfen lassen, ob das Ziel wirklich erreicht ist.
                    if !wrapUp, nudges < 2, OskarAgent.claimsUnperformedAction(answer) {
                        nudges += 1
                        history.append(["role": "user", "content": .string(OskarAgent.unperformedNote)])
                        continue
                    }
                    if !wrapUp, nudges < 2, !extendChecked, OskarAgent.gaveUpEarly(answer) {
                        nudges += 1; extendChecked = true
                        AgentJournal.note("Abgesagt ohne Versuch – soll die Fähigkeit bauen: " + answer.prefix(200))
                        history.append(["role": "user", "content": .string(OskarAgent.extendNote)])
                        continue
                    }
                    if !wrapUp, nudges < 2, CreationTool.forgotEntry(answer) {
                        nudges += 1
                        history.append(["role": "user", "content": .string(CreationTool.forgotNote)])
                        continue
                    }
                    if !wrapUp, verifications < 3, OskarAgent.needsVerification(answer) {
                        verifications += 1
                        held = OskarAgent.HeldAnswer(answer, at: history.count - 1) ?? held
                        AgentJournal.note("Antwort vor der Erfolgskontrolle: " + answer.prefix(600))
                        history.append(["role": "user", "content": .string(OskarAgent.verifyNote(request: text))])
                        continue
                    }
                    speech?.accept()
                    let final = OskarAgent.honestFinal(answer)
                    if let held, held.replaces(final) { history.removeSubrange((held.at + 1)...); return held.text }
                    return final
                }
                // Vor der ersten Aktion am Mac: Plan auf Sinn prüfen lassen (geplante Aufrufe werden noch nicht ausgeführt).
                let names = calls.compactMap { c -> String? in
                    guard let n = c["function"]?["name"]?.string else { return nil }
                    let args = JSON.arguments(c["function"]?["arguments"]?.string ?? "{}")
                    return ToolBox.callKind(n, args)
                }
                if !planChecked, !wrapUp, OskarAgent.wantsPlanCheck(names) {
                    planChecked = true
                    history.removeLast() // geplante Aufrufe verwerfen – sie kommen nach der Prüfung bereinigt neu
                    let intended = calls.map { c in
                        "\(c["function"]?["name"]?.string ?? "") \(c["function"]?["arguments"]?.string?.prefix(120) ?? "")"
                    }
                    history.append(["role": "user", "content": .string(OskarAgent.planReviewNote(request: text, intended: intended))])
                    let plan = try await complete(withTools: false)
                    let planText = plan["content"]?.string ?? ""
                    if let line = planText.split(separator: "\n").last(where: { $0.lowercased().contains("erfolgskriterium") }),
                       let colon = line.firstIndex(of: ":") {
                        ToolBox.successCriterion = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    }
                    AgentJournal.note("Plan: " + planText.replacingOccurrences(of: "\n", with: " / "))
                    history.append(["role": "assistant", "content": .string(planText.isEmpty ? "(kein Plan)" : planText)])
                    history.append(["role": "user", "content": .string(OskarAgent.planGoNote)])
                    continue
                }
                let parsed = calls.map { call -> (name: String, input: JSON) in
                    let argText = call["function"]?["arguments"]?.string ?? "{}"
                    return (call["function"]?["name"]?.string ?? "", JSON.arguments(argText))
                }
                let outputs = await ToolBox.runRound(parsed, images: false, onStatus: onStatus)
                for (call, out) in zip(calls, outputs) {
                    let text = out.content.string ?? out.content.prettyString
                    history.append(["role": "tool", "tool_call_id": call["id"] ?? "",
                                    "content": .string(out.isError ? "Fehler: \(text)" : text)])
                }
                if let done = ToolBox.simpleSuccess(parsed, outputs) {
                    if let held, held.replaces(done) { history.removeSubrange((held.at + 1)...); return held.text }
                    history.append(["role": "assistant", "content": .string(done)])
                    return done
                }
            }
            return "Ich bin noch nicht ganz fertig geworden. Sag „mach weiter“, dann setze ich genau dort fort."
        } catch {
            history.removeSubrange(checkpoint...)
            throw error
        }
    }

    /// Anderes Modell als das eingestellte, z. B. ein schnelleres fürs Telefonat.
    private var modelOverride: String?

    private func complete(withTools: Bool = Prefs.kitToolsEnabled, speech: SpeechGate? = nil) async throws -> JSON {
        guard !key.isEmpty else { throw err("Kein KI-Toolbox-API-Key hinterlegt.") }
        guard let url = URL(string: baseURL + "/chat/completions") else { throw err("Ungültige KI-Toolbox-URL.") }
        var messages = history
        if let l = turnLessons, messages.indices.contains(l.at), let asked = messages[l.at]["content"]?.string {
            messages[l.at] = ["role": "user", "content": .string("\(l.text)\n\n\(asked)")]
        }
        var body: [String: JSON] = [
            "model": .string(modelOverride ?? Personas.active.kitModel),
            "messages": .array([["role": "system", "content": .string(systemOverride ?? OskarAgent.systemPrompt(lessons: false))]] + messages),
        ]
        if withTools { body["tools"] = .array(tools) }
        if speech != nil { body["stream"] = true }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 420 // eine ganze Musterlösung am Stück dauert
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSON.object(body).data()

        let json: JSON?, data: Data, status: Int
        do {
            let response: URLResponse
            if let speech {
                let bytes: URLSession.AsyncBytes
                (bytes, response) = try await URLSession.shared.bytes(for: req)
                (json, data) = try await Self.assemble(bytes.lines) { speech.add($0) }
            } else {
                (data, response) = try await URLSession.shared.data(for: req)
                json = try? JSON.parse(data)
            }
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch let e as StreamError {
            throw err("KI-Toolbox-Fehler: \(e.message.prefix(300))")
        } catch {
            throw err("KI-Toolbox nicht erreichbar – bist du im KIT-Netz oder per VPN verbunden?")
        }
        guard status == 200, let message = json?["choices"]?.array?.first?["message"] else {
            let msg = json?["detail"]?.string ?? json?["error"]?["message"]?.string ?? String(data: data, encoding: .utf8) ?? ""
            throw err("KI-Toolbox-Fehler \(status): \(msg.prefix(300))")
        }
        // Nur die Felder behalten, die wir zurückschicken dürfen.
        var clean: [String: JSON] = ["role": "assistant", "content": message["content"] ?? ""]
        if let calls = message["tool_calls"], calls.array?.isEmpty == false { clean["tool_calls"] = calls }
        return .object(clean)
    }

    struct StreamError: Error { let message: String }

    /// Setzt eine gestreamte Antwort wieder so zusammen, wie sie ungestreamt käme. Server, die nicht streamen (oder einen
    /// Fehler melden), antworten am Stück – dann kommt dieses JSON unverändert zurück, samt Rohtext.
    static func assemble<S: AsyncSequence>(_ lines: S, onText: (String) -> Void) async throws -> (JSON?, Data) where S.Element == String {
        var text = "", plain = "", streamed = false, done = false
        var calls: [Int: (id: String, name: String, arguments: String)] = [:]
        for try await line in lines {
            guard line.hasPrefix("data:") else { if plain.utf8.count < 2_000_000 { plain += line + "\n" }; continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { done = true; continue }
            guard let event = try? JSON.parse(Data(payload.utf8)) else { continue }
            if let e = event["error"], e != .null { throw StreamError(message: e["message"]?.string ?? e.string ?? "Antwort abgebrochen") }
            guard let choice = event["choices"]?.array?.first else { continue }
            streamed = true
            if choice["finish_reason"]?.string != nil { done = true }
            if let t = choice["delta"]?["content"]?.string, !t.isEmpty { text += t; onText(t) }
            for c in choice["delta"]?["tool_calls"]?.array ?? [] {
                let i = c["index"]?.int ?? max(0, calls.count - 1)
                var call = calls[i] ?? ("", "", "")
                if let id = c["id"]?.string, !id.isEmpty { call.id = id }
                if let n = c["function"]?["name"]?.string, !n.isEmpty { call.name = n }
                call.arguments += c["function"]?["arguments"]?.string ?? ""
                calls[i] = call
            }
        }
        guard streamed else {
            let whole = Data(plain.utf8)
            return (try? JSON.parse(whole), whole)
        }
        // Verbindung mittendrin weg: nie eine halbe Antwort oder halbe Werkzeugeingabe für vollständig halten
        guard done else { throw StreamError(message: "Die Antwort brach mittendrin ab.") }
        var message: [String: JSON] = ["role": "assistant", "content": .string(text)]
        if !calls.isEmpty {
            message["tool_calls"] = .array(calls.sorted { $0.key < $1.key }.map { _, c in
                ["id": .string(c.id), "type": "function", "function": ["name": .string(c.name), "arguments": .string(c.arguments)]]
            })
        }
        return (["choices": [["message": .object(message)]]], Data())
    }

    /// Briefing ohne Werkzeuge: JSON per Prompt anfordern und tolerant auslesen.
    static func briefing(system: String, facts: String) async throws -> Briefing {
        let agent = KitToolboxAgent()
        let prompt = system + """

        Antworte ausschließlich mit einem JSON-Objekt ohne weiteren Text:
        {"briefing": "...", "language": "de|en", "song_query": "Titel Künstler", "song_reason": "..."}

        Fakten:
        \(facts)
        """
        agent.history = [["role": "user", "content": .string(prompt)]]
        let text = try await agent.complete(withTools: false)["content"]?.string ?? ""
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}") else {
            throw agent.err("KI-Toolbox lieferte kein gültiges Briefing.")
        }
        return try JSONDecoder().decode(Briefing.self, from: Data(text[open...close].utf8))
    }

    /// Freies Gespräch mit eigenem System-Prompt, ohne Werkzeuge (Verlauf im OpenAI-Format: role/content).
    static func chat(system: String, messages: [JSON], model: String? = nil) async throws -> String {
        let agent = KitToolboxAgent()
        agent.modelOverride = model
        agent.systemOverride = system
        agent.history = messages
        return try await agent.complete(withTools: false)["content"]?.string ?? ""
    }

    /// Einfache Ein-Satz-Anfrage ohne Werkzeuge und Verlauf.
    static func quick(_ prompt: String) async throws -> String {
        let agent = KitToolboxAgent()
        agent.history = [["role": "user", "content": .string(prompt)]]
        return try await agent.complete(withTools: false)["content"]?.string ?? ""
    }

    /// Lädt die verfügbaren Modell-IDs (für die Auswahl in den Einstellungen).
    static func availableModels(baseURL: String, key: String) async throws -> [String] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/models") else { return [] }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = try JSON.parse(data)
        return (json["data"]?.array ?? []).compactMap { $0["id"]?.string }.sorted()
    }

    private func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.KIT", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }
}

/// Gibt entstehenden Text satzweise zum Vorlesen frei. Klingt er nach etwas, das gleich noch berichtigt werden könnte
/// (Ankündigung, „erledigt“ ohne Werkzeug), bleibt ab da alles zurück, bis die Antwort geprüft ist.
@MainActor
final class SpeechGate {
    private let target: (String) -> Void
    private var text = ""
    private var released = 0
    private var held = false

    init(_ target: @escaping (String) -> Void) { self.target = target }

    func add(_ delta: String) {
        text += delta
        guard !held, delta.contains(where: { ".!?…:\n ".contains($0) }), let end = Self.sentenceEnd(text), end > released else { return }
        guard !Self.doubtful(String(text.prefix(end))) else { held = true; return }
        release(to: end)
    }

    /// Die Antwort gilt: den Rest freigeben.
    func accept() { release(to: text.count) }

    private func release(to end: Int) {
        guard end > released else { return }
        target(String(text.dropFirst(released).prefix(end - released)))
        released = end
    }

    /// Zeichen bis hinter das letzte abgeschlossene Satzende (danach muss schon etwas folgen: „3.“ kann „3.5“ werden).
    static func sentenceEnd(_ text: String) -> Int? {
        var end: Int?, count = 0, closes = false
        for c in text {
            if c == "\n" || (closes && c.isWhitespace) { end = count + 1 }
            closes = ".!?…:".contains(c)
            count += 1
        }
        return end
    }

    /// Dieselben Prüfungen wie nach der fertigen Antwort (`KitToolboxAgent.ask`, `AppModel.sendTurn`).
    static func doubtful(_ text: String) -> Bool {
        let request = ToolBox.currentRequest.lowercased()
        let aboutAlarm = (request.contains("wecker") || request.contains("weck mich")) && !ToolBox.callsThisTurn.contains("manage_alarms")
        return aboutAlarm || !AlarmControl.setThisTurn.isEmpty
            || OskarAgent.isAnnouncement(text) || OskarAgent.claimsUnperformedAction(text) || OskarAgent.gaveUpEarly(text) || CreationTool.forgotEntry(text)
            || ToolBox.callsThisTurn.isEmpty && !BoardScript.contains(text) && AppModel.claimsDone(text)
    }
}
