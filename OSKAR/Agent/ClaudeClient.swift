import Foundation

/// Minimaler Claude-Messages-API-Client per URLSession.
/// Swift hat kein offizielles Anthropic-SDK, daher roher HTTP-Zugriff.
struct ClaudeClient: Sendable {
    enum ClientError: LocalizedError {
        case missingKey
        case http(Int, String)
        case refusal(String)

        var errorDescription: String? {
            switch self {
            case .missingKey: return "Kein Anthropic-API-Key hinterlegt. Bitte in den Einstellungen eintragen."
            case .http(let code, let msg): return "Claude-API-Fehler \(code): \(msg)"
            case .refusal(let msg): return msg
            }
        }
    }

    var apiKey: String
    var model: String = "claude-opus-5-5"
    var effort: String = "medium"
    /// Systemprompt und Verlauf zwischen den Runden cachen lassen (schneller und günstiger in der Werkzeug-Schleife).
    var promptCaching = true

    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    /// Sendet eine Anfrage und gibt die rohe JSON-Antwort zurück.
    func send(system: String, messages: [JSON], tools: [JSON] = [], outputSchema: JSON? = nil,
              maxTokens: Int = 16000, toolChoiceNone: Bool = false) async throws -> JSON {
        let request = try makeRequest(system: system, messages: messages, tools: tools, outputSchema: outputSchema,
                                      maxTokens: maxTokens, toolChoiceNone: toolChoiceNone, stream: false)
        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return try JSON.parse(data) }

            let message = (try? JSON.parse(data))?["error"]?["message"]?.string
                ?? String(data: data, encoding: .utf8) ?? "Unbekannter Fehler"
            let retryable = status == 429 || status == 529 || status >= 500
            if retryable && attempt < 2 {
                attempt += 1
                try await Task.sleep(for: .seconds(Double(attempt) * 2))
                continue
            }
            throw ClientError.http(status, message)
        }
    }

    /// Wie `send`, aber gestreamt: Text kommt Stück für Stück über `onText`, sobald Claude ihn schreibt –
    /// so kann OSKAR anfangen zu sprechen, bevor die Antwort fertig ist. Liefert am Ende dieselbe Antwort wie `send`
    /// (alle Inhaltsblöcke inkl. thinking mit Signatur und tool_use mit Eingabe), damit der Verlauf gültig bleibt.
    func stream(system: String, messages: [JSON], tools: [JSON] = [], maxTokens: Int = 16000, toolChoiceNone: Bool = false,
                onText: @escaping @Sendable (String) -> Void) async throws -> JSON {
        let request = try makeRequest(system: system, messages: messages, tools: tools, outputSchema: nil,
                                      maxTokens: maxTokens, toolChoiceNone: toolChoiceNone, stream: true)
        var attempt = 0
        while true {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                var raw = Data()
                for try await b in bytes { raw.append(b); if raw.count > 64_000 { break } }
                let message = (try? JSON.parse(raw))?["error"]?["message"]?.string
                    ?? String(data: raw, encoding: .utf8) ?? "Unbekannter Fehler"
                let retryable = status == 429 || status == 529 || status >= 500
                if retryable && attempt < 2 {
                    attempt += 1
                    try await Task.sleep(for: .seconds(Double(attempt) * 2))
                    continue
                }
                throw ClientError.http(status, message)
            }
            return try await Self.assemble(bytes.lines, onText: onText)
        }
    }

    /// Setzt die Server-Sent-Events einer gestreamten Antwort wieder zur vollständigen Nachricht zusammen.
    static func assemble<S: AsyncSequence>(_ lines: S, onText: (String) -> Void) async throws -> JSON where S.Element == String {
        var message: [String: JSON] = [:]
        var blocks: [[String: JSON]] = []
        var partialInput: [Int: String] = [:]
        for try await line in lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard !payload.isEmpty, let event = try? JSON.parse(Data(payload.utf8)) else { continue }
            switch event["type"]?.string {
            case "message_start":
                if case .object(let m) = event["message"] ?? .null { message = m }
            case "content_block_start":
                let i = event["index"]?.int ?? blocks.count
                guard case .object(let block) = event["content_block"] ?? .null else { continue }
                while blocks.count <= i { blocks.append([:]) }
                blocks[i] = block
            case "content_block_delta":
                guard let i = event["index"]?.int, i < blocks.count, let delta = event["delta"] else { continue }
                switch delta["type"]?.string {
                case "text_delta":
                    let t = delta["text"]?.string ?? ""
                    blocks[i]["text"] = .string((blocks[i]["text"]?.string ?? "") + t)
                    if !t.isEmpty { onText(t) }
                case "thinking_delta":
                    blocks[i]["thinking"] = .string((blocks[i]["thinking"]?.string ?? "") + (delta["thinking"]?.string ?? ""))
                case "signature_delta":
                    blocks[i]["signature"] = .string((blocks[i]["signature"]?.string ?? "") + (delta["signature"]?.string ?? ""))
                case "input_json_delta":
                    partialInput[i, default: ""] += delta["partial_json"]?.string ?? ""
                case "citations_delta":
                    if let c = delta["citation"] {
                        blocks[i]["citations"] = .array((blocks[i]["citations"]?.array ?? []) + [c])
                    }
                default:
                    break
                }
            case "content_block_stop":
                guard let i = event["index"]?.int, i < blocks.count else { continue }
                if let raw = partialInput.removeValue(forKey: i) {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    blocks[i]["input"] = trimmed.isEmpty ? .object([:]) : ((try? JSON.parse(Data(trimmed.utf8))) ?? .object([:]))
                }
            case "message_delta":
                if case .object(let d) = event["delta"] ?? .null { for (k, v) in d { message[k] = v } }
                if let u = event["usage"] { message["usage"] = u }
            case "error":
                let msg = event["error"]?["message"]?.string ?? "Streaming-Fehler"
                throw ClientError.http(event["error"]?["type"]?.string == "overloaded_error" ? 529 : 500, msg)
            default:
                break
            }
        }
        // Blöcke ohne Inhalt (nie gestartet) weglassen, Text-/Thinking-Blöcke ohne Feld vervollständigen
        message["content"] = .array(blocks.filter { !$0.isEmpty }.map { b in
            var b = b
            if b["type"]?.string == "text", b["text"] == nil { b["text"] = "" }
            if b["type"]?.string == "tool_use", b["input"] == nil { b["input"] = .object([:]) }
            return .object(b)
        })
        if message["role"] == nil { message["role"] = "assistant" }
        return .object(message)
    }

    private func makeRequest(system: String, messages: [JSON], tools: [JSON], outputSchema: JSON?,
                             maxTokens: Int, toolChoiceNone: Bool, stream: Bool) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw ClientError.missingKey }

        var outputConfig: [String: JSON] = ["effort": .string(effort)]
        if let schema = outputSchema {
            outputConfig["format"] = ["type": "json_schema", "schema": schema]
        }
        var body: [String: JSON] = [
            "model": .string(model),
            "max_tokens": .int(maxTokens),
            "system": promptCaching ? [["type": "text", "text": .string(system), "cache_control": Self.ephemeral]] : .string(system),
            "messages": .array(promptCaching ? Self.markCacheBreakpoint(messages) : messages),
            "thinking": ["type": "adaptive"],
            "output_config": .object(outputConfig),
            // Bei einer Ablehnung durch Sicherheitsklassifikatoren automatisch
            // serverseitig auf ein passendes Fallback-Modell umleiten.
            "fallbacks": "default",
        ]
        if !tools.isEmpty { body["tools"] = .array(tools) }
        if toolChoiceNone, !tools.isEmpty { body["tool_choice"] = ["type": "none"] }
        if stream { body["stream"] = true }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSON.object(body).data()
        return request
    }

    private static let ephemeral: JSON = ["type": "ephemeral"]

    /// Prompt-Caching: Der Systemprompt (samt der davor liegenden Werkzeug-Definitionen) trägt einen Cache-Punkt,
    /// ein zweiter sitzt am letzten Block der neuesten Nachricht. In der Werkzeug-Schleife muss Claude so nur das Neue
    /// (letztes Werkzeugergebnis) verarbeiten statt jedes Mal Systemprompt, Werkzeuge und ganzen Verlauf von vorn.
    /// Der Verlauf selbst bleibt unverändert – markiert wird nur die Kopie für diese Anfrage.
    static func markCacheBreakpoint(_ messages: [JSON]) -> [JSON] {
        guard let i = messages.indices.last, case .object(var msg) = messages[i] else { return messages }
        var blocks: [JSON]
        if let s = msg["content"]?.string { blocks = [["type": "text", "text": .string(s)]] }
        else if let a = msg["content"]?.array { blocks = a }
        else { return messages }
        // thinking-Blöcke dürfen keinen Cache-Punkt tragen
        guard let j = blocks.indices.last, case .object(var block) = blocks[j],
              !["thinking", "redacted_thinking"].contains(block["type"]?.string ?? "") else { return messages }
        block["cache_control"] = ephemeral
        blocks[j] = .object(block)
        msg["content"] = .array(blocks)
        var out = messages
        out[i] = .object(msg)
        return out
    }

    /// Baut die Verbindung zu api.anthropic.com schon auf (TLS), solange der Nutzer noch spricht –
    /// spart bei der eigentlichen Anfrage ein paar hundert Millisekunden.
    static func preconnect() {
        var r = URLRequest(url: URL(string: "https://api.anthropic.com/")!)
        r.httpMethod = "HEAD"
        r.timeoutInterval = 5
        URLSession.shared.dataTask(with: r).resume()
    }

    /// Fügt alle Text-Blöcke einer Antwort zusammen.
    static func text(of response: JSON) -> String {
        (response["content"]?.array ?? [])
            .filter { $0["type"]?.string == "text" }
            .compactMap { $0["text"]?.string }
            .joined(separator: "\n")
    }
}
