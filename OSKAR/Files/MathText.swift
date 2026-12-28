import Foundation

/// LaTeX-Formeln ohne fremde Bibliothek: einlesen und als MathML (PDF, HTML), Word-Formel oder lesbaren Text ausgeben.
/// Deckt ab, was in Lösungen und Mitschriften vorkommt; Unbekanntes erscheint als Text, statt die Datei scheitern zu lassen.
indirect enum MathNode: Equatable {
    case row([MathNode])
    case ident(String), number(String), op(String), text(String), name(String), space
    case frac(MathNode, MathNode, line: Bool)
    case root(MathNode, MathNode?)
    case script(MathNode, sub: MathNode?, sup: MathNode?, limits: Bool)
    case accent(MathNode, String, below: Bool)
    case fence(String, MathNode, String)
    case table([[MathNode]], left: Bool, pairs: Bool = false)

    static func parse(_ latex: String) -> MathNode {
        var p = MathParser(latex)
        return p.all()
    }
}

struct MathParser {
    private let c: [Character]
    private var i = 0
    private var depth = 0

    init(_ s: String) {
        // In JSON falsch maskiertes LaTeX retten: aus „\frac“ wird sonst Seitenvorschub + „rac“, aus „\text“ Tab + „ext“
        c = Array(s.replacingOccurrences(of: "\u{0C}", with: "\\f").replacingOccurrences(of: "\u{08}", with: "\\b")
            .replacingOccurrences(of: #"\t(?=ext|imes|heta|an\b|au\b|o\b|frac|binom|ilde|riangle)"#, with: "\\\\t", options: .regularExpression)
            .replacingOccurrences(of: #"\r(?=ight|ho\b|angle|floor|ceil|m\{)"#, with: "\\\\r", options: .regularExpression)
            .replacingOccurrences(of: #"\n(?=eq\b|e\b|abla\b|u\b|ot\b|otin\b|exists\b)"#, with: "\\\\n", options: .regularExpression))
    }

    mutating func all() -> MathNode {
        var out: [MathNode] = []
        while i < c.count {
            out.append(contentsOf: items(until: { _ in false }))
            if i < c.count { i += 1 } // überzählige Klammer überspringen
        }
        return .row(out)
    }

    private func command() -> String? {
        guard i < c.count, c[i] == "\\", i + 1 < c.count else { return nil }
        guard c[i + 1].isASCII, c[i + 1].isLetter else { return String(c[i + 1]) }
        var j = i + 1
        while j < c.count, c[j].isASCII, c[j].isLetter { j += 1 }
        return String(c[(i + 1)..<j])
    }
    private mutating func take(_ cmd: String) { i += cmd.count + 1 }
    private mutating func spaces() { while i < c.count, c[i].isWhitespace { i += 1 } }

    /// Liest bis zum Ende, zu einer schließenden Klammer oder zu einem Trenner (nicht verbraucht).
    private mutating func items(until stop: (String) -> Bool) -> [MathNode] {
        var out: [MathNode] = []
        while i < c.count {
            spaces()
            guard i < c.count, c[i] != "}" else { break }
            if c[i] == "&" { if stop("&") { break }; i += 1; continue }
            if let cmd = command(), stop(cmd) { break }
            if c[i] == "^" || c[i] == "_" || c[i] == "'" { out.append(scripts(out.popLast() ?? .row([]))); continue }
            if let n = atom() { out.append(n) }
        }
        return out
    }

    private mutating func scripts(_ base: MathNode) -> MathNode {
        var sub: MathNode?, sup: MathNode?, primes = ""
        while i < c.count {
            spaces()
            guard i < c.count else { break }
            if c[i] == "'" { primes += "′"; i += 1 }
            else if c[i] == "^", sup == nil { i += 1; sup = argument() }
            else if c[i] == "_", sub == nil { i += 1; sub = argument() }
            else if c[i] == "^" || c[i] == "_" { i += 1; _ = argument() }
            else { break }
        }
        if !primes.isEmpty { sup = sup.map { .row([.op(primes), $0]) } ?? .op(primes) }
        var limits = false
        if case .op(let o) = base { limits = "∑∏⋃⋂⨁∐".contains(o) }
        if case .name(let n) = base { limits = ["lim", "max", "min", "sup", "inf", "arg max", "arg min", "lim sup", "lim inf"].contains(n) }
        if case .accent(_, let a, _) = base, a == "⏟" || a == "⏞" { limits = true }
        return .script(base, sub: sub, sup: sup, limits: limits)
    }

    /// {…} oder ein einzelnes Zeichen bzw. Kommando.
    private mutating func argument() -> MathNode {
        spaces()
        guard i < c.count else { return .row([]) }
        if c[i] == "}" { return .row([]) }
        if c[i] == "{" { return group() }
        if c[i].isNumber { i += 1; return .number(String(c[i - 1])) }
        return atom() ?? .row([])
    }
    private mutating func group() -> MathNode {
        i += 1
        depth += 1
        defer { depth -= 1 }
        guard depth < 60 else { i = c.count; return .row([]) }
        let r = items(until: { _ in false })
        if i < c.count { i += 1 }
        return r.count == 1 ? r[0] : .row(r)
    }
    /// Inhalt einer Klammer wörtlich (für \text, \begin …).
    private mutating func raw() -> String {
        spaces()
        guard i < c.count, c[i] == "{" else { return "" }
        var level = 0, s = ""
        while i < c.count {
            let ch = c[i]; i += 1
            if ch == "\\", i < c.count, "{}%$&_#".contains(c[i]) { s.append(c[i]); i += 1; continue }
            if ch == "{" { level += 1; if level == 1 { continue } }
            if ch == "}" { level -= 1; if level == 0 { break } }
            s.append(ch)
        }
        return s
    }
    private mutating func option() -> MathNode? {
        spaces()
        guard i < c.count, c[i] == "[", let end = c[i...].firstIndex(of: "]") else { return nil }
        let inner = String(c[(i + 1)..<end]); i = end + 1
        return MathNode.parse(inner)
    }
    private mutating func delimiter() -> String {
        spaces()
        guard i < c.count else { return "" }
        if let cmd = command() { take(cmd); return Self.fences[cmd] ?? Self.symbols[cmd] ?? cmd }
        i += 1
        return c[i - 1] == "." ? "" : c[i - 1] == "<" ? "⟨" : c[i - 1] == ">" ? "⟩" : String(c[i - 1])
    }

    private mutating func atom() -> MathNode? {
        let ch = c[i]
        if ch == "{" { return group() }
        if ch == "~" { i += 1; return .space }
        if ch == "$" { i += 1; return nil }
        if ch.isNumber {
            var s = ""
            while i < c.count, c[i].isNumber || ((c[i] == "." || c[i] == ",") && i + 1 < c.count && c[i + 1].isNumber) { s.append(c[i]); i += 1 }
            return .number(s)
        }
        guard ch == "\\" else {
            i += 1
            if ch.isLetter { return .ident(String(ch)) }
            return .op(ch == "-" ? "−" : ch == "*" ? "∗" : String(ch))
        }
        guard let cmd = command() else { i += 1; return nil }
        take(cmd)
        switch cmd {
        case "frac", "dfrac", "tfrac", "cfrac": let a = argument(); return .frac(a, argument(), line: true)
        case "binom", "dbinom", "tbinom": let a = argument(); return .fence("(", .frac(a, argument(), line: false), ")")
        case "sqrt": let n = option(); return .root(argument(), n)
        case "text", "textrm", "textit", "textbf", "mbox", "textnormal", "texttt": return .text(raw())
        case "mathrm", "operatorname", "mathsf", "mathtt": if i < c.count, c[i] == "*" { i += 1 }; return .name(MathNode.parse(raw()).plain)
        case "mathbb": let s = raw(); return .ident(Self.double[s] ?? s)
        case "mathbf", "boldsymbol", "bm", "mathcal", "mathfrak", "mathscr", "mathit", "displaystyle", "textstyle", "limits", "nolimits", "ensuremath":
            return ["displaystyle", "textstyle", "limits", "nolimits"].contains(cmd) ? nil : argument()
        case "color", "textcolor": _ = raw(); return cmd == "color" ? nil : argument()
        case "boxed", "fbox": return .fence("▢", argument(), "▢")   // Kasten ums Ergebnis
        case "bar", "overline": return .accent(argument(), "‾", below: false)
        case "underline": return .accent(argument(), "_", below: true)
        case "hat", "widehat": return .accent(argument(), "^", below: false)
        case "tilde", "widetilde": return .accent(argument(), "~", below: false)
        case "vec", "overrightarrow": return .accent(argument(), "→", below: false)
        case "dot": return .accent(argument(), "˙", below: false)
        case "ddot": return .accent(argument(), "¨", below: false)
        case "underbrace": return .accent(argument(), "⏟", below: true)
        case "overbrace": return .accent(argument(), "⏞", below: false)
        case "overset", "stackrel": let a = argument(); return .script(argument(), sub: nil, sup: a, limits: true)
        case "underset": let a = argument(); return .script(argument(), sub: a, sup: nil, limits: true)
        case "xrightarrow": return .script(.op("⟶"), sub: nil, sup: argument(), limits: true)
        case "left":
            let l = delimiter()
            let inner = items(until: { $0 == "right" })
            var r = ""
            if command() == "right" { take("right"); r = delimiter() }
            return .fence(l, .row(inner), r)
        case "right": return .op(delimiter())
        case "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr", "middle": return .op(delimiter())
        case "begin": return environment(raw())
        case "end": _ = raw(); return nil
        case "not":
            let n = argument().plain
            return .op(["=": "≠", "∈": "∉", "⊂": "⊄", "∣": "∤", "|": "∤", "≡": "≢"][n] ?? n + "\u{338}")
        case "pmod": return .row([.space, .op("("), .name("mod"), .space, argument(), .op(")")])
        case "bmod", "mod": return .row([.space, .name("mod"), .space])
        case "quad", "qquad", ",", ";", ":", " ", ">": return .space
        case "!", "\\", "label", "tag", "nonumber", "notag", "hline":
            if cmd == "label" { _ = raw(); return nil }
            if cmd == "tag" { return .text("(" + raw() + ")") }
            return cmd == "\\" ? .space : nil
        case "{", "}", "%", "$", "&", "#", "_", "|": return .op(cmd == "|" ? "‖" : cmd)
        default:
            if let n = Self.names[cmd] { return .name(n) }
            if let s = Self.symbols[cmd] { return s.first!.isLetter ? .ident(s) : .op(s) }
            if let f = Self.fences[cmd] { return .op(f) }
            return .text(cmd)
        }
    }

    private mutating func environment(_ name: String) -> MathNode {
        depth += 1
        defer { depth -= 1 }
        if name.hasPrefix("array") || name.hasPrefix("alignat") { spaces(); if i < c.count, c[i] == "{" { _ = raw() } }
        var rows: [[MathNode]] = [[]]
        while i < c.count, depth < 60 {
            let cell = items(until: { $0 == "&" || $0 == "\\" || $0 == "end" })
            rows[rows.count - 1].append(.row(cell))
            guard i < c.count else { break }
            if c[i] == "&" { i += 1; continue }
            if command() == "\\" { take("\\"); _ = option(); rows.append([]); continue }
            if command() == "end" { take("end"); _ = raw(); break }
            i += 1
        }
        rows.removeAll { $0.allSatisfy { $0 == .row([]) } }
        let aligned = ["align", "aligned", "split", "gather", "gathered", "equation", "eqnarray", "alignat", "multline"].contains { name.hasPrefix($0) }
        let t = MathNode.table(rows, left: name.hasPrefix("cases") || aligned, pairs: aligned)
        switch name.replacingOccurrences(of: "*", with: "") {
        case "pmatrix": return .fence("(", t, ")")
        case "bmatrix": return .fence("[", t, "]")
        case "vmatrix": return .fence("|", t, "|")
        case "Bmatrix": return .fence("{", t, "}")
        case "cases": return .fence("{", t, "")
        default: return t
        }
    }

    static let names: [String: String] = {
        var d = Dictionary(uniqueKeysWithValues: ["sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "lg", "exp",
            "lim", "max", "min", "sup", "inf", "det", "dim", "ker", "gcd", "deg", "arg", "Pr", "hom"].map { ($0, $0) })
        d["limsup"] = "lim sup"; d["liminf"] = "lim inf"; d["argmax"] = "arg max"; d["argmin"] = "arg min"
        return d
    }()
    static let fences = ["{": "{", "}": "}", "|": "‖", "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
                         "lvert": "|", "rvert": "|", "vert": "|", "lVert": "‖", "rVert": "‖", "Vert": "‖", "lbrace": "{", "rbrace": "}", "lbrack": "[", "rbrack": "]"]
    static let double = ["R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "E": "𝔼", "F": "𝔽", "K": "𝕂", "1": "𝟙", "V": "𝕍"]
    static let symbols = ["alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ",
        "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
        "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "ell": "ℓ", "hbar": "ℏ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ",
        "cdot": "⋅", "times": "×", "div": "÷", "pm": "±", "mp": "∓", "ast": "∗", "star": "⋆", "circ": "∘", "bullet": "•", "oplus": "⊕", "otimes": "⊗", "ominus": "⊖", "odot": "⊙",
        "le": "≤", "leq": "≤", "leqslant": "≤", "ge": "≥", "geq": "≥", "geqslant": "≥", "ne": "≠", "neq": "≠", "ll": "≪", "gg": "≫", "approx": "≈", "sim": "∼", "simeq": "≃",
        "cong": "≅", "equiv": "≡", "propto": "∝", "coloneqq": "≔", "lt": "<", "gt": ">", "mid": "∣", "nmid": "∤", "parallel": "∥", "perp": "⟂", "models": "⊨", "vdash": "⊢",
        "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇", "nsubseteq": "⊈", "cup": "∪", "cap": "∩", "setminus": "∖", "emptyset": "∅", "varnothing": "∅",
        "forall": "∀", "exists": "∃", "nexists": "∄", "neg": "¬", "lnot": "¬", "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨", "top": "⊤", "bot": "⊥",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "gets": "←", "leftrightarrow": "↔", "Rightarrow": "⇒", "implies": "⟹", "Leftarrow": "⇐", "impliedby": "⟸", "Leftrightarrow": "⇔",
        "iff": "⟺", "longrightarrow": "⟶", "Longrightarrow": "⟹", "mapsto": "↦", "uparrow": "↑", "downarrow": "↓", "nearrow": "↗", "searrow": "↘", "hookrightarrow": "↪", "rightleftharpoons": "⇌",
        "sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮", "bigcup": "⋃", "bigcap": "⋂", "bigoplus": "⨁", "partial": "∂", "nabla": "∇", "infty": "∞",
        "dots": "…", "ldots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "angle": "∠", "triangle": "△", "square": "□", "Box": "□", "blacksquare": "■", "qed": "∎", "checkmark": "✓", "degree": "°",
        "prime": "′", "colon": ":", "therefore": "∴", "because": "∵", "euro": "€", "S": "§", "backslash": "\\", "dagger": "†", "lightning": "↯", "bigstar": "★"]
}

// MARK: - Ausgabe

extension String {
    var xml: String {
        String(unicodeScalars.filter { $0.value >= 32 || $0.value == 9 || $0.value == 10 }) // in XML verbotene Zeichen
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension MathNode {
    func mathML(display: Bool) -> String {
        "<math xmlns=\"http://www.w3.org/1998/Math/MathML\"\(display ? " display=\"block\"" : "")><mrow>\(ml(display))</mrow></math>"
    }
    private func ml(_ big: Bool) -> String {
        func r(_ n: MathNode) -> String { "<mrow>\(n.ml(big))</mrow>" }
        switch self {
        case .row(let a): return a.map { $0.ml(big) }.joined()
        case .ident(let s): return "<mi>\(s.xml)</mi>"
        case .number(let s): return "<mn>\(s.xml)</mn>"
        case .op(let s): return "()[]{}|‖⟨⟩⌊⌋⌈⌉".contains(s) ? "<mo stretchy=\"false\">\(s.xml)</mo>" : "<mo>\(s.xml)</mo>"
        case .text(let s): return "<mtext>\(s.replacingOccurrences(of: " ", with: "\u{A0}").xml)</mtext>"
        case .name(let s): return "<mi mathvariant=\"normal\">\(s.xml)</mi><mspace width=\"0.17em\"/>"
        case .space: return "<mspace width=\"0.6em\"/>"
        case .frac(let a, let b, let line): return "<mfrac\(line ? "" : " linethickness=\"0\"")>\(r(a))\(r(b))</mfrac>"
        case .root(let a, let n): return n.map { "<mroot>\(r(a))\(r($0))</mroot>" } ?? "<msqrt>\(a.ml(big))</msqrt>"
        case .script(let b, let sub, let sup, let limits):
            var base = r(b)
            if case .name(let s) = b { base = "<mi mathvariant=\"normal\">\(s.xml)</mi>" } else if case .op(let s) = b { base = "()[]{}|‖⟨⟩⌊⌋⌈⌉".contains(s) ? b.ml(big) : "<mo>\(s.xml)</mo>" }
            let over = limits && big, gap = { if case .name = b { return "<mspace width=\"0.17em\"/>" }; return "" }()
            switch (sub, sup) {
            case (let x?, let y?): return (over ? "<munderover>\(base)\(r(x))\(r(y))</munderover>" : "<msubsup>\(base)\(r(x))\(r(y))</msubsup>") + gap
            case (let x?, nil): return (over ? "<munder>\(base)\(r(x))</munder>" : "<msub>\(base)\(r(x))</msub>") + gap
            case (nil, let y?): return (over ? "<mover>\(base)\(r(y))</mover>" : "<msup>\(base)\(r(y))</msup>") + gap
            default: return base
            }
        case .accent(let a, let m, let below):
            return below ? "<munder accentunder=\"true\">\(r(a))<mo>\(m.xml)</mo></munder>" : "<mover accent=\"true\">\(r(a))<mo>\(m.xml)</mo></mover>"
        case .fence("▢", let a, _): return "<mrow style=\"border:1px solid;padding:0.2em 0.35em\">\(r(a))</mrow>"
        case .fence(let l, let a, let e): return "<mrow><mo fence=\"true\" stretchy=\"true\">\(l.xml)</mo>\(r(a))<mo fence=\"true\" stretchy=\"true\">\(e.xml)</mo></mrow>"
        case .table(let rows, let left, let pairs):
            // Ausrichtung an &: abwechselnd rechts- und linksbündig wie in align; Fallunterscheidungen links
            return "<mtable>" + rows.map { row in
                "<mtr>" + row.enumerated().map { k, cell in
                    let side = !left ? "center" : pairs && row.count > 1 && k % 2 == 0 ? "right" : "left"
                    return "<mtd style=\"text-align:\(side);padding:0.25em \(pairs ? "0.15em" : "0.45em")\">\(cell.ml(big))</mtd>"
                }.joined() + "</mtr>"
            }.joined() + "</mtable>"
        }
    }

    /// Echte, in Word bearbeitbare Formel.
    var word: String { "<m:oMath>\(om)</m:oMath>" }
    private var om: String {
        func run(_ s: String, _ upright: Bool = false) -> String {
            "<m:r>\(upright ? "<m:rPr><m:sty m:val=\"p\"/></m:rPr>" : "")<w:rPr><w:rFonts w:ascii=\"Cambria Math\" w:hAnsi=\"Cambria Math\"/></w:rPr><m:t xml:space=\"preserve\">\(s.xml)</m:t></m:r>"
        }
        func e(_ tag: String, _ n: MathNode) -> String { "<m:\(tag)>\(n.om)</m:\(tag)>" }
        switch self {
        case .row(let a): return a.map(\.om).joined()
        case .ident(let s), .number(let s), .op(let s): return run(s)
        case .text(let s): return run(s, true)
        case .name(let s): return run(s + "\u{2009}", true)
        case .space: return run("  ")
        case .frac(let a, let b, let line): return "<m:f>\(line ? "" : "<m:fPr><m:type m:val=\"noBar\"/></m:fPr>")\(e("num", a))\(e("den", b))</m:f>"
        case .root(let a, let n): return "<m:rad>\(n == nil ? "<m:radPr><m:degHide m:val=\"1\"/></m:radPr>" : "")\(e("deg", n ?? .row([])))\(e("e", a))</m:rad>"
        case .script(let b, let sub, let sup, let limits):
            if limits {
                var x = b.om
                if let sub { x = "<m:limLow><m:e>\(x)</m:e>\(e("lim", sub))</m:limLow>" }
                if let sup { x = "<m:limUpp><m:e>\(x)</m:e>\(e("lim", sup))</m:limUpp>" }
                return x
            }
            if let sub, let sup { return "<m:sSubSup>\(e("e", b))\(e("sub", sub))\(e("sup", sup))</m:sSubSup>" }
            if let sub { return "<m:sSub>\(e("e", b))\(e("sub", sub))</m:sSub>" }
            if let sup { return "<m:sSup>\(e("e", b))\(e("sup", sup))</m:sSup>" }
            return b.om
        case .accent(let a, let m, let below):
            if m == "‾" || m == "_" { return "<m:bar><m:barPr><m:pos m:val=\"\(below ? "bot" : "top")\"/></m:barPr>\(e("e", a))</m:bar>" }
            if m == "⏟" || m == "⏞" { return "<m:groupChr><m:groupChrPr><m:chr m:val=\"\(m)\"/><m:pos m:val=\"\(below ? "bot" : "top")\"/></m:groupChrPr>\(e("e", a))</m:groupChr>" }
            let chr = ["^": "\u{302}", "~": "\u{303}", "→": "\u{20D7}", "˙": "\u{307}", "¨": "\u{308}"][m] ?? "\u{302}"
            return "<m:acc><m:accPr><m:chr m:val=\"\(chr)\"/></m:accPr>\(e("e", a))</m:acc>"
        case .fence("▢", let a, _): return "<m:borderBox>\(e("e", a))</m:borderBox>"
        case .fence(let l, let a, let r): return "<m:d><m:dPr><m:begChr m:val=\"\(l.xml)\"/><m:endChr m:val=\"\(r.xml)\"/></m:dPr>\(e("e", a))</m:d>"
        case .table(let rows, _, _):
            let n = rows.map(\.count).max() ?? 0
            guard n > 0 else { return "" }
            return "<m:m><m:mPr><m:mcs><m:mc><m:mcPr><m:count m:val=\"\(n)\"/><m:mcJc m:val=\"left\"/></m:mcPr></m:mc></m:mcs></m:mPr>"
                + rows.map { row in "<m:mr>" + (0..<n).map { e("e", $0 < row.count ? row[$0] : .row([])) }.joined() + "</m:mr>" }.joined() + "</m:m>"
        }
    }

    /// Lesbar in reinem Text: x² , (a+b)/2, √(x).
    var plain: String {
        func wrap(_ n: MathNode) -> String { let s = n.plain; return s.count > 1 && s.contains { !$0.isLetter && !$0.isNumber && $0 != "," } ? "(\(s))" : s }
        func raised(_ n: MathNode, _ map: [Character: Character], _ mark: String) -> String {
            let s = n.plain.filter { $0 != " " }, t = s.compactMap { map[$0] }
            return !s.isEmpty && t.count == s.count ? String(t) : mark + wrap(n)
        }
        switch self {
        case .row(let a): return a.map(\.plain).joined()
        case .ident(let s), .number(let s), .text(let s): return s
        case .name(let s): return s + " "
        case .op(let s): return "=≠≤≥<>≈≡⇒⟹⇔⟺→∈∉⊂⊆∪∩∧∨+−±×⋅∼≔↦∣".contains(s) ? " \(s) " : s == "," ? ", " : s
        case .space: return " "
        case .frac(let a, let b, let line): return line ? wrap(a) + "/" + wrap(b) : "\(a.plain) über \(b.plain)"
        case .root(let a, let n): return (n.map { raised($0, Self.sup, "") } ?? "") + "√" + wrap(a)
        case .script(let b, let sub, let sup, _):
            var base = b.plain
            while base.last == " " { base.removeLast() }
            if case .op = b { base = base.trimmingCharacters(in: .whitespaces) }
            var tail = ""
            if case .name = b { tail = " " }
            return base + (sub.map { raised($0, Self.sub, "_") } ?? "") + (sup.map { raised($0, Self.sup, "^") } ?? "") + tail
        case .accent(let a, let m, _):
            let mark = ["^": "\u{302}", "~": "\u{303}", "→": "\u{20D7}", "˙": "\u{307}", "¨": "\u{308}", "‾": "\u{304}"][m] ?? ""
            return a.plain.count == 1 ? a.plain + mark : a.plain
        case .fence("▢", let a, _): return a.plain
        case .fence(let l, let a, let r): return l + a.plain + r
        case .table(let rows, let left, _): return rows.map { $0.map(\.plain).joined(separator: left ? " " : ", ") }.joined(separator: "; ")
        }
    }
    private static let sup = Dictionary(uniqueKeysWithValues: zip("0123456789+−=()nixTk′", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱˣᵀᵏ′"))
    private static let sub = Dictionary(uniqueKeysWithValues: zip("0123456789+−=()aeoxijknm", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₒₓᵢⱼₖₙₘ"))
}
