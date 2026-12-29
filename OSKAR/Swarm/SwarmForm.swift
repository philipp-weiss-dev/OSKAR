import Foundation
import simd

/// Was der Schwarm in einem Werk darstellt: Er sitzt darin und trägt dessen wichtigsten Wert.
/// Maße in Schwarm-Einheiten; `CreationKit` zeichnet dieselbe Form als feine Linie darunter – beide müssen übereinstimmen.
struct SwarmForm: Equatable, Sendable {
    enum Kind: String, Sendable { case kugel, ring, welle, balken, linie }
    var kind = Kind.kugel
    /// Anteil 0…1 (Ring, Welle) bzw. Größe der Kugel.
    var value: Float = 1
    /// Linie: je 0…1. Balken: −1…1 als Anteil der ganzen Spanne, Negatives wächst von der Nulllinie nach unten.
    var values: [Float] = []
    /// Breite durch Höhe des Platzes, mindestens 1.
    var aspect: Float = 1

    /// Dieselbe Form mit anderen Werten? Dann gleiten die Punkte einfach weiter, statt sich neu zu sammeln.
    func continues(_ o: SwarmForm) -> Bool { kind == o.kind && values.count == o.values.count }

    /// Anteil der kürzeren Seite des Platzes, den eine Schwarm-Einheit einnimmt.
    var fill: Double { kind == .kugel ? 0.2 + 0.18 * Double(max(0, min(1, value))) : 0.42 }

    /// Markiert Punkte, die auf der Oberfläche der Welle treiben (`Point.arc`).
    static let afloat: Float = -2

    func points(count: Int) -> [SwarmFigure.Point] {
        (0..<max(0, count)).map { i in
            // Gleichmäßig gestreute, aber für jeden Punkt immer gleiche Lage – so folgt er dem Wert, ohne zu springen
            let u = Self.spread(i, 0.754_877_666_2), v = Self.spread(i, 0.569_840_291), f = (Float(i) + 0.5) / Float(count)
            switch kind {
            case .kugel: return .init(pos: .zero)
            case .ring:
                let a = f * 2 * .pi, r = 0.92 + (u - 0.5) * 0.075
                let lit = value >= 0.999 ? 1 : Self.step((value - f) / 0.012 + 0.5), head = value > 0.004 && value < 0.999 ? max(0, 1 - abs(value - f) / 0.014) : 0
                return .init(pos: SIMD2(sin(a) * r, cos(a) * r), bright: 0.13 + 0.9 * lit + 0.7 * head)
            case .welle:
                if i % 4 == 0 {
                    let a = f * 2 * .pi
                    return .init(pos: SIMD2(sin(a), cos(a)) * 0.92, bright: 0.4)
                }
                let top = 0.92 * (2 * max(0, min(1, value)) - 1), low: Float = -0.88, y = low + max(0, min(0.88, top) - low) * v.squareRoot()
                let half = max(0, 0.88 * 0.88 - y * y).squareRoot(), near = max(0, 1 - (top - y) / 0.16)
                return .init(pos: SIMD2((2 * u - 1) * half, y), bright: (0.34 + 0.85 * near) * min(1, value * 10), arc: Self.afloat)
            case .balken:
                let n = max(1, values.count), k = min(n - 1, i * n / count), reach = 0.98 * min(3.2, max(1, aspect)), slot = 2 * reach / Float(n), w = min(0.62 * slot, 0.34)
                let own = values.isEmpty ? 0 : values[k], zero = max(0, -(values.min() ?? 0)), h = max(0.03, 1.5 * abs(own)) * (own < 0 ? -1 : 1)
                return .init(pos: SIMD2(-reach + slot * (Float(k) + 0.5) + (u - 0.5) * w, -0.74 + 1.5 * zero + h * v), bright: 0.42 + 0.6 * v * v)
            case .linie:
                guard values.count > 1 else { return .init(pos: .zero, bright: 0) }
                let reach = 0.98 * min(3.2, max(1, aspect)), at = f * Float(values.count - 1), k = min(values.count - 2, Int(at))
                let y = -0.74 + 1.5 * (values[k] + (values[k + 1] - values[k]) * (at - Float(k))), x = -reach + 2 * reach * f
                // Ein Teil rieselt unter die Linie, damit sie wie ein beleuchteter Hang wirkt
                if i % 3 == 0 { return .init(pos: SIMD2(x, y + (-0.8 - y) * v * v), bright: 0.4 * (1 - v)) }
                return .init(pos: SIMD2(x, y + (u - 0.5) * 0.05), bright: 0.95)
            }
        }
    }

    private static func spread(_ i: Int, _ step: Double) -> Float {
        let x = 0.5 + Double(i) * step
        return Float(x - x.rounded(.down))
    }
    private static func step(_ x: Float) -> Float { let c = max(0, min(1, x)); return c * c * (3 - 2 * c) }
}

/// Funken zwischen Schwarm und Werk: Beim Erscheinen trägt er das Licht zu den Teilen, bei einer Berührung und beim Schließen kehrt es zu ihm zurück.
/// Reine Rechnung in Punkten der Schwarmfläche; gezeichnet wird in `SwarmView`.
struct SwarmSparks {
    struct Request { var area: CGRect; var inward: Bool; var count: Int; var delay: Float = 0 }
    private struct Spark { var place: SIMD2<Float>; var inward: Bool; var bow: Float; var age: Float; var life: Float; var size: Float }
    struct Light { var at: SIMD2<Float>; var size: Float; var bright: Float }

    private var all: [Spark] = []
    static let most = 240
    var isEmpty: Bool { all.isEmpty }

    /// Verteilt die Funken auf dem Rand der Fläche.
    mutating func add(_ r: Request) {
        guard r.area.width.isFinite, r.area.height.isFinite, r.area.minX.isFinite, r.area.minY.isFinite else { return }
        let w = Float(r.area.width), h = Float(r.area.height), start = Float.random(in: 0...1)
        for i in 0..<max(0, min(r.count, Self.most - all.count)) {
            var d = ((Float(i) / Float(r.count) + start).truncatingRemainder(dividingBy: 1)) * 2 * (w + h)
            var p = SIMD2(Float(r.area.minX), Float(r.area.minY))
            if d < w { p.x += d } else if d < w + h { p += SIMD2(w, d - w) } else if d < 2 * w + h { p += SIMD2(2 * w + h - d, h) } else { d -= 2 * w + h; p.y += h - d }
            all.append(Spark(place: p, inward: r.inward, bow: .random(in: -0.22...0.22), age: -r.delay - .random(in: 0...0.22), life: .random(in: 0.55...0.95), size: .random(in: 0.7...1.3)))
        }
    }

    /// `home`: Mitte des Schwarms, `radius`: seine Größe – beides jetzt, damit Funken auch einen wandernden Schwarm treffen.
    mutating func step(dt: Float, home: SIMD2<Float>, radius: Float) -> [Light] {
        guard !all.isEmpty else { return [] }
        for i in all.indices { all[i].age += dt }
        all.removeAll { $0.age >= $0.life }
        return all.compactMap { s in
            guard s.age > 0 else { return nil }
            let t = s.age / s.life, e = s.inward ? t * t * (1.6 - 0.6 * t) : 1 - (1 - t) * (1 - t) * (1 - t)
            let way = home - s.place, far = simd_length(way), edge = far > 1 ? home - way / far * min(far, radius * 0.7) : home
            let a = s.inward ? s.place : edge, b = s.inward ? edge : s.place, d = b - a
            return Light(at: a + d * e + SIMD2(-d.y, d.x) * (s.bow * sin(e * .pi)), size: s.size, bright: sin(min(1, t * 1.05) * .pi).squareRoot() * 0.85)
        }
    }
}
