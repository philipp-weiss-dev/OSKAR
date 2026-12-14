import Foundation

/// Rezept von einer Webseite – exakt übernommen (Zutaten, Mengen, Schritte, Zeiten), nichts umformuliert.
/// Zuerst aus den strukturierten Rezeptdaten der Seite (schema.org/Recipe als JSON-LD, das haben fast alle Rezeptseiten);
/// nur wenn die fehlen, zieht das Modell Zutaten und Schritte wortgetreu aus dem Seitentext.
struct CopilotRecipe: Equatable {
    var title: String
    var yield: String
    var ingredients: [String]
    var steps: [String]
    var url: URL

    enum RecipeError: LocalizedError {
        case download, notFound
        var errorDescription: String? {
            switch self {
            case .download: return "Die Rezeptseite ließ sich nicht laden."
            case .notFound: return "Auf der Seite habe ich kein Rezept gefunden."
            }
        }
    }

    /// Erste Web-Adresse im Text („…backen nach https://…“).
    static func link(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let ns = text as NSString
        return detector?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))?.url
            .flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
    }

    static func load(_ url: URL) async throws -> CopilotRecipe {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("de-DE,de;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode ?? 0 < 400 else { throw RecipeError.download }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        if let r = fromJSONLD(html, url: url), !r.steps.isEmpty { return r }
        return try await fromText(html, url: url)
    }

    // MARK: Strukturierte Daten

    static func fromJSONLD(_ html: String, url: URL) -> CopilotRecipe? {
        let rx = try! NSRegularExpression(pattern: #"<script[^>]*application/ld\+json[^>]*>(.*?)</script>"#,
                                          options: [.caseInsensitive, .dotMatchesLineSeparators])
        let ns = html as NSString
        for m in rx.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { continue }
            if let recipe = findRecipe(obj) { return build(recipe, url: url) }
        }
        return nil
    }

    private static func findRecipe(_ obj: Any) -> [String: Any]? {
        if let dict = obj as? [String: Any] {
            let type = dict["@type"]
            if (type as? String)?.lowercased() == "recipe" || (type as? [String])?.contains(where: { $0.lowercased() == "recipe" }) == true {
                return dict
            }
            for key in ["@graph", "mainEntity", "itemListElement"] {
                if let inner = dict[key], let found = findRecipe(inner) { return found }
            }
        } else if let list = obj as? [Any] {
            for item in list { if let found = findRecipe(item) { return found } }
        }
        return nil
    }

    private static func build(_ r: [String: Any], url: URL) -> CopilotRecipe {
        func text(_ any: Any?) -> String { clean((any as? String) ?? "") }
        let ingredients = ((r["recipeIngredient"] ?? r["ingredients"]) as? [Any] ?? []).map { text($0) }.filter { !$0.isEmpty }
        var steps: [String] = []
        func collect(_ any: Any?) {
            if let s = any as? String {
                // Ein einziger Textblock: an Zeilen/Absätzen teilen, Wortlaut bleibt
                steps += clean(s, keepLines: true).components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else if let list = any as? [Any] {
                list.forEach(collect)
            } else if let d = any as? [String: Any] {
                if let items = d["itemListElement"] {
                    // Abschnitt („Für den Teig“): Name als eigener Schritt-Kopf, damit nichts verloren geht
                    let generic: Set<String> = ["zubereitung", "anleitung", "schritte", "instructions", "directions", "method", "zubereitungsschritte"]
                    if let name = d["name"] as? String, !name.isEmpty, !generic.contains(clean(name).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": "))) {
                        steps.append(clean(name) + ":")
                    }
                    collect(items)
                } else if let t = d["text"] as? String {
                    steps.append(clean(t))
                } else if let n = d["name"] as? String {
                    steps.append(clean(n))
                }
            }
        }
        collect(r["recipeInstructions"])
        let yieldValue: String = {
            if let y = r["recipeYield"] as? String { return clean(y) }
            if let y = r["recipeYield"] as? [Any] { return y.compactMap { $0 as? String }.map { clean($0) }.first ?? "" }
            if let y = r["recipeYield"] as? NSNumber { return y.stringValue }
            return ""
        }()
        return CopilotRecipe(title: text(r["name"]), yield: yieldValue, ingredients: ingredients,
                             steps: steps.filter { !$0.isEmpty }, url: url)
    }

    /// HTML-Reste und Entities entfernen – sonst nichts am Wortlaut ändern.
    static func clean(_ s: String, keepLines: Bool = false) -> String {
        var t = s
        if keepLines { t = t.replacingOccurrences(of: #"(?i)<br\s*/?>|</p>|</li>"#, with: "\n", options: .regularExpression) }
        t = t.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " ",
                        "&frac12;": "½", "&frac14;": "¼", "&frac34;": "¾", "&deg;": "°", "&ndash;": "–", "&mdash;": "—"]
        for (k, v) in entities { t = t.replacingOccurrences(of: k, with: v) }
        // Numerische Entities (&#246; / &#xF6;)
        let rx = try! NSRegularExpression(pattern: #"&#(x?)([0-9a-fA-F]+);"#)
        let ns = t as NSString
        var out = ""
        var cursor = 0
        for m in rx.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            let hex = ns.substring(with: m.range(at: 1)) == "x"
            if let code = UInt32(ns.substring(with: m.range(at: 2)), radix: hex ? 16 : 10), let u = Unicode.Scalar(code) { out += String(Character(u)) }
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        let spaces = keepLines ? #"[ \t]+"# : #"\s+"#
        return out.replacingOccurrences(of: spaces, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Ohne strukturierte Daten

    private static func fromText(_ html: String, url: URL) async throws -> CopilotRecipe {
        var body = html.replacingOccurrences(of: #"(?is)<(script|style|nav|header|footer|aside)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
        body = clean(body, keepLines: true)
        body = String(body.prefix(24_000))
        let prompt = """
        Unten steht der Text einer Rezeptseite. Übernimm das Rezept EXAKT – Wortlaut, Mengen, Einheiten, Zeiten und Temperaturen \
        genau wie auf der Seite, nichts umformulieren, nichts ergänzen, nichts weglassen, keine Schritte zusammenfassen. \
        Antworte nur mit JSON: {"title": "...", "yield": "...", "ingredients": ["..."], "steps": ["..."]}. \
        Gibt es kein Rezept, antworte {"title": "", "yield": "", "ingredients": [], "steps": []}.

        \(body)
        """
        let answer = try await CopilotBrain.text(prompt)
        guard let open = answer.firstIndex(of: "{"), let close = answer.lastIndex(of: "}"),
              let json = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [String: Any] else {
            throw RecipeError.notFound
        }
        let steps = (json["steps"] as? [String] ?? []).filter { !$0.isEmpty }
        guard !steps.isEmpty else { throw RecipeError.notFound }
        return CopilotRecipe(title: json["title"] as? String ?? "", yield: json["yield"] as? String ?? "",
                             ingredients: json["ingredients"] as? [String] ?? [], steps: steps, url: url)
    }

    /// Für das Modell: das Rezept wörtlich, mit der Pflicht, es exakt einzuhalten.
    var promptNote: String {
        var t = "Rezept von \(url.host ?? "der Seite") – EXAKT so umsetzen (Mengen, Einheiten, Zeiten, Temperaturen, Reihenfolge; nichts ändern, nichts weglassen): „\(title)“"
        if !yield.isEmpty { t += " (\(yield))" }
        t += "\nZutaten: " + ingredients.joined(separator: "; ")
        return t
    }
}
