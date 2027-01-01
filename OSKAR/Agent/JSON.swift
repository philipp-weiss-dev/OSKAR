import Foundation

/// Typfreier JSON-Wert. Hält Claude-Antworten verlustfrei, damit Content-Blöcke
/// (inkl. thinking-Blöcke) unverändert in den Verlauf zurückgespielt werden können.
enum JSON: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    var int: Int? {
        switch self { case .int(let i): return i; case .double(let d): return Int(d); default: return nil }
    }
    var double: Double? {
        switch self { case .int(let i): return Double(i); case .double(let d): return d; default: return nil }
    }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }

    /// Feste Feldreihenfolge: Ein Dictionary liefert sie sonst bei jedem Aufruf anders. Dann sieht dieselbe Anfrage für den
    /// Server jedes Mal neu aus, und er muss Anweisungen und Werkzeuge (16.000 Token) von vorn lesen statt aus dem Cache.
    func data() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        return try enc.encode(self)
    }
    static func parse(_ data: Data) throws -> JSON { try JSONDecoder().decode(JSON.self, from: data) }

    /// Werkzeugeingabe eines Modells. Manche schreiben LaTeX darin mit nur einem \ („\(“, „\sum“) – das ist ungültiges JSON
    /// und würde sonst die ganze Eingabe kosten.
    static func arguments(_ text: String) -> JSON {
        if let j = try? parse(Data(text.utf8)) { return j }
        let fixed = text.replacingOccurrences(of: #"\\(\\|["/bfnrt]|u[0-9a-fA-F]{4})|\\"#, with: "\u{1}$1", options: .regularExpression)
            .replacingOccurrences(of: #"\x01(?=\\|["/bfnrt]|u[0-9a-fA-F]{4})"#, with: #"\\"#, options: .regularExpression)
            .replacingOccurrences(of: "\u{1}", with: #"\\"#)
        return (try? parse(Data(fixed.utf8))) ?? [:]
    }

    /// Wandelt Codable-Werte (z. B. Tool-Ergebnisse) in JSON um.
    static func from<T: Encodable>(_ value: T) -> JSON {
        (try? JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(value))) ?? .null
    }

    var prettyString: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(data: enc.encode(self), encoding: .utf8)) ?? ""
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
                ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByFloatLiteral, ExpressibleByNilLiteral {
    init(stringLiteral v: String) { self = .string(v) }
    init(integerLiteral v: Int) { self = .int(v) }
    init(booleanLiteral v: Bool) { self = .bool(v) }
    init(floatLiteral v: Double) { self = .double(v) }
    init(nilLiteral: ()) { self = .null }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }
}
