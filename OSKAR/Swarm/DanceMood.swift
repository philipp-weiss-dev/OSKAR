import Foundation

/// Was eine Song-Stimmung für den Tanz bedeutet: Lieblingsgestalten, Kraft und zweite Farbe.
struct DanceMood {
    /// Antrieb (0…1), Wucht der Explosionen, Kraft des Pulses, Haltung (hängend < 0 < gehoben).
    var energy: Float = 0, burst: Float = 0, bounce: Float = 0, lift: Float = 0
    var color = Persona.RGB(r: 0, g: 0, b: 0)
    private var liking = [Float](repeating: 0, count: DanceFormation.allCases.count)

    func likes(_ f: DanceFormation) -> Float { liking[f.rawValue] }

    init(_ mix: MoodMix) {
        for (mood, share) in mix.parts {
            let t = Self.traits(mood)
            energy += t.energy * share; burst += t.burst * share; bounce += t.bounce * share; lift += t.lift * share
            color.r += t.color.0 * Double(share); color.g += t.color.1 * Double(share); color.b += t.color.2 * Double(share)
            for (k, f) in t.shapes.enumerated() { liking[f.rawValue] += share * (1 - 0.15 * Float(k % 3)) }
        }
        // Gemischte Farben werden blass – wieder kräftigen
        let mean = (color.r + color.g + color.b) / 3, top = max(0.01, max(color.r, color.g, color.b))
        func strong(_ x: Double) -> Double { min(1, max(0, mean + (x - mean) * 1.45) / top) }
        color = Persona.RGB(r: strong(color.r), g: strong(color.g), b: strong(color.b))
    }

    private struct Traits {
        var energy: Float, burst: Float, bounce: Float, lift: Float
        var color: (Double, Double, Double)
        var shapes: [DanceFormation]
    }
    private static func traits(_ m: MusicMood) -> Traits {
        switch m {
        case .entspannt: .init(energy: 0.18, burst: 0.4, bounce: 0.6, lift: 0, color: (0.10, 0.80, 0.75), shapes: [.tide, .bloom, .flock, .swirl, .evert, .coil, .aurora, .blossom])
        case .vertraeumt: .init(energy: 0.22, burst: 0.5, bounce: 0.6, lift: 0.02, color: (0.78, 0.36, 1.0), shapes: [.bloom, .tide, .flock, .evert, .swirl, .coil, .galaxy, .aurora])
        case .elegant: .init(energy: 0.42, burst: 0.55, bounce: 0.75, lift: 0.02, color: (0.60, 0.30, 1.0), shapes: [.flock, .orbit, .split, .braid, .coil, .evert, .infinity, .helix])
        case .romantisch: .init(energy: 0.32, burst: 0.55, bounce: 0.85, lift: 0, color: (1.0, 0.32, 0.58), shapes: [.split, .bloom, .tide, .swirl, .braid, .coil, .heart, .couple])
        case .froehlich: .init(energy: 0.62, burst: 0.85, bounce: 1.35, lift: 0.05, color: (1.0, 0.68, 0.22), shapes: [.orb, .bloom, .streamers, .braid, .knot, .evert, .infinity, .blossom])
        case .festlich: .init(energy: 0.62, burst: 1.1, bounce: 1.1, lift: 0.04, color: (1.0, 0.76, 0.30), shapes: [.streamers, .bloom, .orb, .evert, .braid, .tangle, .blossom, .ring])
        case .episch: .init(energy: 0.66, burst: 1.3, bounce: 0.9, lift: 0.02, color: (1.0, 0.46, 0.20), shapes: [.orbit, .flock, .streamers, .evert, .knot, .braid, .galaxy, .ring])
        case .energisch: .init(energy: 0.82, burst: 1.15, bounce: 1.2, lift: 0, color: (1.0, 0.22, 0.68), shapes: [.storm, .streamers, .orb, .knot, .tangle, .braid, .helix, .ring])
        case .wild: .init(energy: 0.95, burst: 1.35, bounce: 1.3, lift: 0, color: (1.0, 0.18, 0.24), shapes: [.storm, .streamers, .split, .tangle, .knot, .evert, .vortex, .ring])
        case .melancholisch: .init(energy: 0.15, burst: 0.3, bounce: 0.5, lift: -0.09, color: (0.16, 0.62, 0.86), shapes: [.tide, .flock, .bloom, .coil, .swirl, .evert, .aurora, .galaxy])
        }
    }
}

extension DanceCharacter {
    /// Stimmung nur aus dem Klang geschätzt – für Songs, zu denen keine bekannt ist.
    func mood(bpm: Double?) -> MoodMix {
        switch drive(bpm: bpm) {
        case 0.62...: major < 0 ? MoodMix([(.energisch, 60), (.wild, 40)]) : MoodMix([(.energisch, 55), (.festlich, 45)])
        case 0.45..<0.62: major < 0 ? MoodMix([(.episch, 50), (.energisch, 50)]) : MoodMix([(.froehlich, 65), (.energisch, 35)])
        // Schwerer Bass in Moll (Hip-Hop, RnB) ist lässig, nicht traurig
        case 0.3..<0.46 where major < 0 && depth > 0.6: MoodMix([(.elegant, 55), (.energisch, 45)])
        case 0.3..<0.45: major < 0 ? MoodMix([(.elegant, 60), (.melancholisch, 40)]) : MoodMix([(.elegant, 50), (.froehlich, 50)])
        default: major < 0 ? MoodMix([(.melancholisch, 65), (.vertraeumt, 35)]) : MoodMix([(.entspannt, 50), (.vertraeumt, 50)])
        }
    }
}

extension DanceStyle {
    var label: String {
        switch self {
        case .auto: "Automatisch"
        case .flowing: "Fließend"
        case .groove: "Groove"
        case .spectacle: "Spektakel"
        }
    }
    var detail: String {
        switch self {
        case .auto: "Passt sich jedem Song an: ruhige Songs schweben, wilde explodieren."
        case .flowing: "Große, ruhige Bewegungen, lange Bögen, sanfte Höhepunkte."
        case .groove: "Betont den Takt: kräftiger Puls und mehr Wiegen."
        case .spectacle: "Schnelle Wechsel, viel Tempo und große Explosionen."
        }
    }
}
