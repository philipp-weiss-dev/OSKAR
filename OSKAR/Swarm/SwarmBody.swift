import Foundation
import simd

/// Der Schwarm als ein Lebewesen: eine Achse vom Ende zum Kopf und sieben Arten, sich um sie zu winden, die ineinander übergehen.
/// Tanz, Ruhe und Gespräch benutzen denselben Körper und stellen nur ein, wie stark, wie schnell und in welche Richtung.
struct SwarmBody: Sendable {
    /// Anteile: Schlängeln, Auswringen, Krümmen, Atmen, Tasten, Wickeln, Einschnüren (wie in `DanceWinding`).
    var gait = SIMD8<Float>(repeating: 0)
    /// Wie weit er sich windet (0 = Kugel), wie viele Windungen er schlägt, kleine Wellen auf den großen.
    var amount: Float = 0, fine: Float = 1, ripple: Float = 0
    /// Stand der Bewegung (Bogenmaß, läuft weiter).
    var wind: Float = 0
    /// Ab diesem Abstand zur Mitte werden Schweife weich eingefangen.
    var reach: Float = 1.15
    private(set) var axis = SIMD3<Float>(1, 0, 0), flank = SIMD3<Float>(0, 1, 0), belly = SIMD3<Float>(0, 0, 1)

    /// Richtung des Körpers: `q` rund um den Betrachter, `up` nach oben geneigt.
    mutating func point(_ q: Float, up: Float) {
        axis = SIMD3(cos(q) * cos(up), sin(q) * cos(up), 0.55 * sin(up)); axis /= simd_length(axis)
        let away = SIMD3<Float>(-sin(q), cos(q), 0)
        flank = away - axis * simd_dot(away, axis); flank /= max(0.01, simd_length(flank))
        belly = simd_cross(axis, flank)
    }

    /// Derselbe Körper in einem anderen Koordinatensystem.
    func turned(_ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>) -> SwarmBody {
        func turn(_ v: SIMD3<Float>) -> SIMD3<Float> { x * v.x + y * v.y + z * v.z }
        var b = self; b.axis = turn(axis); b.flank = turn(flank); b.belly = turn(belly)
        return b
    }

    /// Biegt einen Punkt mit dem Körper mit. Nachbarn bewegen sich fast gleich – deshalb wirkt der Schwarm wie ein Wesen.
    func bend(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let s = simd_dot(v, axis)
        var a = simd_dot(v, flank), b = simd_dot(v, belly), l = s
        let k = gait * amount
        // Schlängeln: eine Welle läuft vom Kopf zum Ende
        let run = s * (1.1 + 1.0 * fine) - wind
        a += k[0] * 0.27 * sin(run); b += k[0] * 0.18 * cos(run)
        // Auswringen: die Enden verdrehen sich gegeneinander, die Mitte wird schmal. Wickeln: innen dreht er gegen außen
        let deep = 0.55 - min(1.1, (a * a + b * b).squareRoot())
        let q = k[1] * 1.3 * s * sin(wind * 0.5) + k[5] * 1.7 * deep * sin(wind * 0.5 + 1.1), c = cos(q), n = sin(q)
        // Einschnüren: Wülste wandern durch den Körper
        let slim = (1 - k[1] * 0.20 * max(0, 1 - s * s * 1.6)) * (1 + k[6] * 0.17 * sin(s * (1.8 + 1.9 * fine) - wind))
        (a, b) = ((a * c - b * n) * slim, (a * n + b * c) * slim)
        // Kräuseln: kleine Wellen auf den großen
        let small = 0.06 * ripple * amount
        if small > 0 { let curl = s * (3.5 + 3 * fine) - wind * 2; a += small * sin(curl); b += small * cos(curl) }
        // Krümmen: rollt sich ein und wieder auf
        a += k[2] * 0.34 * (s * s - 0.32) * sin(wind * 0.5 + 0.6)
        // Strecken und Ducken wie beim Atemholen
        let e = k[3] * 0.16 * sin(wind); l *= 1 + e; a *= 1 - 0.5 * e; b *= 1 - 0.5 * e
        // Tasten: Der Kopf reckt sich vor und schaut sich um, das Ende folgt
        let head = max(0, s - 0.1), out = k[4] * head * head * 0.55
        l += out * (0.6 + 0.4 * sin(wind * 0.5)); a += out * 0.8 * sin(wind); b += out * 0.5 * cos(wind * 0.5)
        let p = axis * l + flank * a + belly * b
        // Weit ausholende Schweife weich abfangen, damit die Kugel erahnbar bleibt und nichts an den Rand stößt
        let far = simd_length(p)
        return far > reach ? p * ((reach + (far - reach) * 0.45) / far) : p
    }
}
