import Foundation
import simd

/// OSKARs Grundstimmung über Stunden – wie bei Menschen: Ein schönes Gespräch hebt die Laune noch eine Weile,
/// spät abends wird es ruhiger. Zwei Werte (Valenz: gedrückt … gut gelaunt, Erregung: ruhig … lebhaft, je −1…1),
/// die langsam zur tageszeitlichen Ruhelage zurückkehren (Halbwertszeit ~45 min).
/// Wirkt dezent auf den Ruhe-Schwarm, auf Stimme (Ausdruck, Tempo) und als eine Zeile im Prompt.
@MainActor
enum MoodState {
    private static let d = UserDefaults.standard
    private static let halfLife: Double = 45 * 60

    /// Ruhelage je Tageszeit: nachts ruhig, morgens noch etwas verhalten, tagsüber wach.
    static func rest(at date: Date = Date()) -> SIMD2<Double> {
        let h = Calendar.current.component(.hour, from: date)
        switch h {
        case 22...23, 0..<6: return SIMD2(0.05, -0.35)
        case 6..<9: return SIMD2(0.05, -0.1)
        case 9..<18: return SIMD2(0.1, 0.1)
        default: return SIMD2(0.1, -0.05)
        }
    }

    /// Aktuelle Stimmung (Valenz, Erregung) – gespeicherter Wert, seitdem zur Ruhelage abgeklungen.
    static var current: SIMD2<Double> {
        let rest = rest()
        guard let at = d.object(forKey: "mood.at") as? Date else { return rest }
        let stored = SIMD2(d.double(forKey: "mood.v"), d.double(forKey: "mood.a"))
        let k = pow(0.5, Date().timeIntervalSince(at) / halfLife)
        return rest + (stored - rest) * k
    }

    private static func store(_ m: SIMD2<Double>) {
        d.set(max(-1, min(1, m.x)), forKey: "mood.v")
        d.set(max(-1, min(1, m.y)), forKey: "mood.a")
        d.set(Date(), forKey: "mood.at")
        refreshSwarm()
    }

    private static func point(_ e: Emotion) -> SIMD2<Double>? {
        switch e {
        case .neutral: nil
        case .freude: SIMD2(0.6, 0.35)
        case .begeistert: SIMD2(0.8, 0.8)
        case .ruhe: SIMD2(0.3, -0.5)
        case .zuneigung: SIMD2(0.6, 0)
        case .neugierig: SIMD2(0.3, 0.4)
        case .ueberrascht: SIMD2(0.2, 0.7)
        case .besorgt: SIMD2(-0.5, 0.4)
        case .traurig: SIMD2(-0.7, -0.4)
        }
    }

    /// OSKAR hat ein Gefühl gezeigt (Emotions-Tag in der Antwort) – färbt die Grundstimmung ein wenig.
    static func felt(_ e: Emotion, weight: Double = 1) {
        guard let p = point(e) else { return }
        let m = current
        store(m + (p - m) * 0.12 * weight)
    }

    /// Der Nutzer klang so (beim Zuhören erkannt) – Mitgefühl färbt etwas schwächer.
    static func userFelt(_ e: Emotion) { felt(e, weight: 0.5) }

    /// Abweichung von der Ruhelage tagsüber – so viel „Laune“ ist gerade spürbar.
    private static var offset: SIMD2<Double> { current - SIMD2(0.1, 0.05) }

    /// So sieht „neutral“ gerade aus – kaum merklich: etwas heller und lebhafter bei guter Laune, ruhiger und gedämpfter sonst.
    static var feel: Emotion.Feel {
        let m = current
        var f = Emotion.Feel()
        f.scale = Float(1 + 0.02 * m.x)
        f.speed = Float(1 + 0.18 * m.y)
        f.bright = Float(1 + 0.08 * m.x + 0.05 * m.y)
        f.lift = Float(0.015 * m.x)
        f.waveAmp = Float(max(0, -m.y) * 0.012)
        f.rate = Float(0.5 + 0.3 * max(0, m.y + 0.5))
        return f
    }

    /// Ausdruck der Stimme etwas lebhafter oder gedämpfter (Chatterbox: ± 0,08).
    static var exaggerationOffset: Double { 0.08 * offset.y }
    /// Tempo ± 2,5 %.
    static var tempoFactor: Double { 1 + 0.025 * max(-1, min(1, offset.y)) }

    /// Eine Zeile für den Prompt – nur, wenn die Stimmung deutlich von der Ruhelage abweicht.
    static var promptLine: String? {
        let m = current
        var parts: [String] = []
        if m.x > 0.3 { parts.append("gut gelaunt") } else if m.x < -0.25 { parts.append("etwas gedrückt (nach einem ernsten Gespräch)") }
        if m.y > 0.35 { parts.append("lebhaft") } else if m.y < -0.25 { parts.append("ruhig") }
        guard !parts.isEmpty else { return nil }
        return "Deine Grundstimmung gerade: \(parts.joined(separator: " und ")) – lass das nur dezent im Ton durchklingen, nicht erwähnen."
    }

    /// Ruhe-Schwarm auf die aktuelle Stimmung setzen (beim Start, nach Gefühlen, ab und zu wegen des Abklingens).
    static func refreshSwarm() { SwarmSignal.shared.baseline = QuietCompany.shared.mooded(feel) }
}
