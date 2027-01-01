import Foundation

/// Rechnet Funktionsterme wie „x^2 - 3x + 1“, „sin(2x)/x“ oder „\frac{1}{x}“ aus – für Graphen, Tangenten und Flächen.
indirect enum BoardFunction {
    case number(Double), x
    case add(BoardFunction, BoardFunction), sub(BoardFunction, BoardFunction), mul(BoardFunction, BoardFunction), div(BoardFunction, BoardFunction), pow(BoardFunction, BoardFunction)
    case neg(BoardFunction), call(String, BoardFunction)

    func callAsFunction(_ v: Double) -> Double {
        switch self {
        case .number(let n): return n
        case .x: return v
        case .add(let a, let b): return a(v) + b(v)
        case .sub(let a, let b): return a(v) - b(v)
        case .mul(let a, let b): return a(v) * b(v)
        case .div(let a, let b): return a(v) / b(v)
        case .pow(let a, let b):
            let base = a(v), e = b(v)
            // Ungerade Wurzeln aus Negativem, z. B. x^(1/3)
            if base < 0, e != e.rounded(), case let k = (1 / e).rounded(), abs(1 / e - k) < 1e-9, Int(k) % 2 != 0 { return -Foundation.pow(-base, e) }
            return Foundation.pow(base, e)
        case .neg(let a): return -a(v)
        case .call(let f, let a): return Self.functions[f]?(a(v)) ?? .nan
        }
    }

    /// Steigung an einer Stelle.
    func slope(_ v: Double) -> Double { let h = max(1e-5, abs(v) * 1e-5); return (self(v + h) - self(v - h)) / (2 * h) }

    static let functions: [String: (Double) -> Double] = [
        "sin": sin, "cos": cos, "tan": tan, "asin": asin, "acos": acos, "atan": atan, "arcsin": asin, "arccos": acos, "arctan": atan,
        "sinh": sinh, "cosh": cosh, "tanh": tanh, "exp": exp, "ln": log, "log": log10, "lg": log10, "sqrt": sqrt, "wurzel": sqrt, "abs": abs,
        "floor": { $0.rounded(.down) }, "ceil": { $0.rounded(.up) }, "sign": { $0 > 0 ? 1 : $0 < 0 ? -1 : 0 }, "sgn": { $0 > 0 ? 1 : $0 < 0 ? -1 : 0 },
    ]

    static func parse(_ raw: String) -> BoardFunction? {
        var p = Parser(plain(raw))
        guard !p.c.isEmpty, let f = p.sum(), p.i == p.c.count else { return nil }
        return f
    }

    /// LaTeX und Schreibweisen aus dem Unterricht auf schlichte Terme bringen.
    private static func plain(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "$", with: "")
        if let eq = s.lastIndex(of: "=") { s = String(s[s.index(after: eq)...]) }
        for (a, b) in ["\\left": "", "\\right": "", "\\cdot": "*", "\\times": "*", "\\pi": "π", "\\,": "", "−": "-", "·": "*", "×": "*", "²": "^2", "³": "^3", "**": "^", "√": "sqrt", "[": "(", "]": ")"] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        s = s.replacingOccurrences(of: #"\\d?frac"#, with: "\\\\frac", options: .regularExpression)
        for _ in 0..<12 {   // von innen nach außen
            let before = s
            s = s.replacingOccurrences(of: #"\\frac\s*\{([^{}]*)\}\s*\{([^{}]*)\}"#, with: "(($1)/($2))", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\sqrt\s*\{([^{}]*)\}"#, with: "sqrt($1)", options: .regularExpression)
            s = s.replacingOccurrences(of: #"([\^_])\{([^{}]*)\}"#, with: "$1($2)", options: .regularExpression)
            if s == before { break }
        }
        s = s.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
        s = s.replacingOccurrences(of: #"(\d),(\d)"#, with: "$1.$2", options: .regularExpression)
        return s.lowercased().filter { !$0.isWhitespace }
    }

    private struct Parser {
        let c: [Character]
        var i = 0
        private var depth = 0
        private var bars = 0
        private let variable: Character

        init(_ s: String) {
            c = Array(s.prefix(200))
            let bare = s.replacingOccurrences(of: #"[a-z]{2,}"#, with: "", options: .regularExpression)
            variable = bare.contains("x") ? "x" : bare.contains("t") ? "t" : "x"
        }

        mutating func sum() -> BoardFunction? {
            depth += 1; defer { depth -= 1 }
            guard depth < 40, var a = product() else { return nil }
            while i < c.count, c[i] == "+" || c[i] == "-" {
                let plus = c[i] == "+"; i += 1
                guard let b = product() else { return nil }
                a = plus ? .add(a, b) : .sub(a, b)
            }
            return a
        }
        private mutating func product() -> BoardFunction? {
            guard var a = signed() else { return nil }
            while i < c.count {
                if c[i] == "*" || c[i] == "/" || c[i] == ":" {
                    let times = c[i] == "*"; i += 1
                    guard let b = signed() else { return nil }
                    a = times ? .mul(a, b) : .div(a, b)
                } else if c[i].isLetter || c[i].isNumber || c[i] == "(" || (c[i] == "|" && bars == 0) {
                    guard let b = power() else { return nil }   // 2x, 3(x+1), x sin(x)
                    a = .mul(a, b)
                } else { break }
            }
            return a
        }
        private mutating func signed() -> BoardFunction? {
            depth += 1; defer { depth -= 1 }
            guard depth < 60, i < c.count else { return nil }
            if c[i] == "-" { i += 1; return signed().map { .neg($0) } }
            if c[i] == "+" { i += 1; return signed() }
            return power()
        }
        private mutating func power() -> BoardFunction? {
            guard let a = atom() else { return nil }
            guard i < c.count, c[i] == "^" else { return a }
            i += 1
            return signed().map { .pow(a, $0) }
        }
        private mutating func atom() -> BoardFunction? {
            guard i < c.count else { return nil }
            if c[i] == "(" {
                i += 1
                let outer = bars; bars = 0; defer { bars = outer }
                guard let a = sum(), i < c.count, c[i] == ")" else { return nil }
                i += 1
                return a
            }
            if c[i] == "|", bars == 0 {
                i += 1; bars += 1; defer { bars -= 1 }
                guard let a = sum(), i < c.count, c[i] == "|" else { return nil }
                i += 1
                return .call("abs", a)
            }
            if c[i].isNumber {
                var s = ""
                while i < c.count, c[i].isNumber || (c[i] == "." && i + 1 < c.count && c[i + 1].isNumber) { s.append(c[i]); i += 1 }
                return Double(s).map { .number($0) }
            }
            if c[i] == "π" { i += 1; return .number(.pi) }
            guard c[i].isLetter else { return nil }
            var j = i
            while j < c.count, c[j].isLetter { j += 1 }
            let word = String(c[i..<j])
            // Längster passender Name zuerst: „xsin(x)“ ist x · sin(x)
            for n in stride(from: word.count, through: 2, by: -1) {
                let name = String(word.prefix(n))
                if name == "pi" { i += 2; return .number(.pi) }
                guard BoardFunction.functions[name] != nil else { continue }
                i += n
                var raised: BoardFunction?
                if i < c.count, c[i] == "^" { i += 1; raised = atom(); if raised == nil { return nil } }   // sin^2(x)
                guard var a = i < c.count && c[i] == "(" ? atom() : signed() else { return nil }
                if c[i - 1] != ")" { while i < c.count, c[i] == variable || c[i] == "π", let b = power() { a = .mul(a, b) } }   // sin 2x
                return raised.map { .pow(.call(name, a), $0) } ?? .call(name, a)
            }
            if c[i] == variable { i += 1; return .x }
            if c[i] == "e" { i += 1; return .number(M_E) }
            return nil
        }
    }
}
