import Foundation

/// Satzmelodie eines gerenderten Stücks, je 50 ms: Tonhöhe relativ zum Stück (−1 tief … 1 hoch) und Betonung (0…1).
/// Menschen bewegen beim Reden den Kopf mit Tonhöhe und Betonung, nicht mit der Lautstärke – der Schwarm macht das nach.
struct Prosody: Sendable {
    static let frame = 0.05
    var pitch: [Float]
    var stress: [Float]

    /// Grundfrequenz per normierter Autokorrelation (auf ~12 kHz verkleinert, 75–400 Hz), dazu Lautheit.
    /// Rein rechnerisch, ohne Modell; ein paar Millisekunden je Sekunde Audio – läuft außerhalb des Haupt-Threads.
    nonisolated static func analyze(_ input: [Float], rate: Double) -> Prosody {
        // Auf ~12 kHz verkleinern (Mittelwert benachbarter Werte reicht für die Tonhöhe der Stimme)
        let step = max(1, Int((rate / 12_000).rounded()))
        let sr = rate / Double(step)
        var x = [Float]()
        x.reserveCapacity(input.count / step + 1)
        var i = 0
        while i + step <= input.count {
            var s: Float = 0
            for k in 0..<step { s += input[i + k] }
            x.append(s / Float(step))
            i += step
        }
        let hop = Int(sr * frame), win = Int(sr * 0.04)
        let minLag = Int(sr / 400), maxLag = Int(sr / 75)
        guard hop > 0, x.count > win + maxLag else { return Prosody(pitch: [], stress: []) }
        var energy: [Float] = []
        var f0: [Float?] = []
        var start = 0
        while start + win <= x.count {
            var e: Float = 0
            for k in start..<(start + win) { e += x[k] * x[k] }
            energy.append(sqrt(e / Float(win)))
            f0.append(nil)
            if start + win + maxLag <= x.count {
                var rs = [Float](repeating: 0, count: maxLag + 1)
                var best: Float = 0
                for lag in minLag...maxLag {
                    var xy: Float = 0, yy: Float = 0
                    for k in start..<(start + win) {
                        let b = x[k + lag]
                        xy += x[k] * b
                        yy += b * b
                    }
                    rs[lag] = xy / max(1e-9, sqrt(e * yy))
                    best = max(best, rs[lag])
                }
                // Kürzeste Periode nahe am Maximum nehmen (Vielfache der Periode korrelieren genauso gut → Oktavfehler)
                if best > 0.5, let lag = (minLag...maxLag).first(where: { l in
                    rs[l] >= best * 0.9 && (l == minLag || rs[l] >= rs[l - 1]) && (l == maxLag || rs[l] >= rs[l + 1])
                }) {
                    f0[f0.count - 1] = Float(sr) / Float(lag)
                }
            }
            start += hop
        }
        let peak = energy.max() ?? 0
        guard peak > 0 else { return Prosody(pitch: energy.map { _ in 0 }, stress: energy.map { _ in 0 }) }
        // Nur stimmhafte, hörbare Stellen zählen
        for j in f0.indices where energy[j] < peak * 0.12 { f0[j] = nil }
        let voiced = f0.compactMap { $0 }.sorted()
        guard !voiced.isEmpty else { return Prosody(pitch: energy.map { _ in 0 }, stress: energy.map { _ in 0 }) }
        let median = voiced[voiced.count / 2]
        // Halbtöne zum Median, ±6 Halbtöne → −1…1; stimmlose Stellen klingen zur Mitte aus
        var pitch: [Float] = []
        var held: Float = 0
        for v in f0 {
            if let v {
                held = max(-1, min(1, 12 * log2(v / median) / 6))
            } else {
                held *= 0.8
            }
            pitch.append(held)
        }
        // leicht glätten (Oktavsprünge der Schätzung dämpfen)
        if pitch.count > 2 {
            var s = pitch
            for j in 1..<(pitch.count - 1) { s[j] = 0.25 * pitch[j - 1] + 0.5 * pitch[j] + 0.25 * pitch[j + 1] }
            pitch = s
        }
        // Betonung: lauter als die Umgebung (~0,45 s) und eher hoch
        let norm = energy.map { $0 / peak }
        var stress: [Float] = []
        for j in norm.indices {
            let lo = max(0, j - 4), hi = min(norm.count - 1, j + 4)
            var avg: Float = 0
            for k in lo...hi { avg += norm[k] }
            avg /= Float(hi - lo + 1)
            let s = (norm[j] - avg) * 2.5 + max(0, pitch[j]) * 0.3
            stress.append(f0[j] == nil ? 0 : max(0, min(1, s)))
        }
        return Prosody(pitch: pitch, stress: stress)
    }
}
