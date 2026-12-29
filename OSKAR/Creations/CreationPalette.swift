import Foundation

/// Farben eines Werks. Es darf seinen eigenen Ton wählen; der Schwarm nimmt ihn an, solange es offen ist.
/// Jede Farbe ist auf Schwarz gut lesbar (mindestens 5,5:1), und die Farben für Reihen liegen weit auseinander.
struct CreationPalette: Equatable {
    /// Töne, aus denen das Modell wählt. Ohne Angabe gilt die Farbe der sprechenden Persona.
    static let tones: [(name: String, rgb: Persona.RGB)] = [
        ("blau", .oskar),
        ("tuerkis", .init(r: 0.05, g: 0.75, b: 0.8)),
        ("gruen", .init(r: 0.2, g: 0.85, b: 0.35)),
        ("gold", .init(r: 1, g: 0.72, b: 0.15)),
        ("orange", .init(r: 1, g: 0.45, b: 0.12)),
        ("rot", .init(r: 1, g: 0.2, b: 0.25)),
        ("rosa", .init(r: 1, g: 0.35, b: 0.7)),
        ("violett", .init(r: 0.6, g: 0.3, b: 1)),
        ("silber", .init(r: 0.85, g: 0.88, b: 0.95)),
    ]
    static func tone(_ name: String?) -> Persona.RGB? { name.flatMap { n in tones.first { $0.name == n }?.rgb } }
    /// Nur bekannte Namen behalten, auch mit Umlaut geschrieben.
    static func toneName(_ raw: String?) -> String? {
        let n = (raw ?? "").lowercased().replacingOccurrences(of: "ü", with: "ue").trimmingCharacters(in: .whitespaces)
        return tones.contains { $0.name == n } ? n : nil
    }

    let accent: Persona.RGB
    let others: [Persona.RGB]

    init(_ base: Persona.RGB) {
        var a = base == .oskar ? Persona.RGB(r: 0.35, g: 0.65, b: 1) : base.mix(.white, 0.2)
        while Self.contrast(a) < 5.5 { a = a.mix(.white, 0.12) }
        accent = a
        // Der Reihe nach immer die Farbe, die am weitesten von allen bisherigen weg liegt
        var left: [Persona.RGB] = [.init(r: 0.44, g: 0.69, b: 1), .init(r: 0.49, g: 0.88, b: 0.78), .init(r: 0.96, g: 0.73, b: 0.44),
                                   .init(r: 0.78, g: 0.61, b: 1), .init(r: 1, g: 0.6, b: 0.72), .init(r: 0.76, g: 0.9, b: 0.45)]
        var chosen = [a]
        while chosen.count < 4 {
            let i = left.indices.max { x, y in Self.apart(left[x], chosen) < Self.apart(left[y], chosen) }!
            chosen.append(left.remove(at: i))
        }
        others = Array(chosen.dropFirst())
    }

    private static func apart(_ c: Persona.RGB, _ all: [Persona.RGB]) -> Double {
        all.map { pow(c.r - $0.r, 2) * 0.9 + pow(c.g - $0.g, 2) * 1.4 + pow(c.b - $0.b, 2) * 0.7 }.min() ?? 0
    }

    /// Kontrast auf Schwarz nach WCAG.
    static func contrast(_ c: Persona.RGB) -> Double {
        func l(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return (0.2126 * l(c.r) + 0.7152 * l(c.g) + 0.0722 * l(c.b) + 0.05) / 0.05
    }

    var css: String {
        func rgb(_ c: Persona.RGB) -> String { "rgb(\(Int((c.r * 255).rounded())),\(Int((c.g * 255).rounded())),\(Int((c.b * 255).rounded())))" }
        return "--accent:\(rgb(accent));" + others.enumerated().map { "--c\($0 + 2):\(rgb($1))" }.joined(separator: ";")
    }
}
