import Foundation
import simd

/// Die Trägheit des fliegenden Schwarms: Der Kopf sitzt genau auf der Flugbahn, der Rest hängt an weichen Federn dahinter.
/// So entsteht im Flug ein kurzer Schweif, der beim Bremsen aufläuft und ausschwingt, und die Haut wabbelt nach.
/// Reine Rechnung; der Kopf bleibt immer exakt, damit jeder Klick da sitzt, wo er hingehört.
struct SwarmJelly {
    typealias Point = SIMD2<Double>

    private struct Node { var at: Point; var speed = Point.zero }
    /// Eigenschwingung der Haut mit `n` Beulen: (cos, sin)-Anteil und dessen Tempo.
    private struct Wave { let n: Double, omega: Double, damping: Double, gain: Double; var value = Point.zero, speed = Point.zero }

    private(set) var head = Point.zero
    private var headSpeed = Point.zero
    private var lastRadius = 0.0
    private var nodes: [Node] = []
    private var clock = 0.0
    private var waves = [Wave(n: 2, omega: 21, damping: 0.17, gain: 1.0), Wave(n: 3, omega: 29, damping: 0.16, gain: 0.9),
                         Wave(n: 4, omega: 38, damping: 0.18, gain: 0.55)]
    /// Ruhiges Wogen, auch wenn nichts passiert.
    private var calm = 0.0

    /// Glieder hinter dem Kopf und wie weit jedes höchstens zurückhängt: zusammen ein kurzer Schweif, keine Schleppe.
    static let links = 4
    static let reachPerLink = 13.0
    static let deepestDent = 0.24

    mutating func reset(at p: Point) {
        head = p; headSpeed = .zero
        nodes = Array(repeating: Node(at: p), count: Self.links)
        for i in waves.indices { waves[i].value = .zero; waves[i].speed = .zero }
    }

    mutating func step(dt: Double, head p: Point, speed: Double, radius: Double, still: Bool) {
        guard dt > 0, p.x.isFinite, p.y.isFinite else { return }
        // Ortswechsel ohne Flug: nicht quer über den Bildschirm nachziehen
        if nodes.isEmpty || still || simd_distance(p, head) > speed * dt * 2 + 60 {
            reset(at: p); lastRadius = radius; calm = 0
            return
        }
        clock += dt
        calm += ((still ? 0 : 1) - calm) * (1 - exp(-dt * 2))
        let n = max(1, Int((dt * 480).rounded(.up))), h = dt / Double(n)
        let from = head, v = (p - head) / dt, before = headSpeed
        let push = (v - headSpeed) / dt, pinch = (radius - lastRadius) / dt
        for k in 1...n {
            let t = Double(k) / Double(n)
            var ahead = Node(at: from + (p - from) * t, speed: before + (v - before) * t)
            for i in nodes.indices {
                // Nach hinten weicher, dadurch läuft eine Welle durch den Schweif
                let w = 90.0 - 5 * Double(i), force: Point = (ahead.at - nodes[i].at) * (w * w)
                let drag: Point = nodes[i].speed * -1.0 * (2 * 0.5 * w)
                nodes[i].speed += (force + drag) * h
                nodes[i].at += nodes[i].speed * h
                ahead = nodes[i]
            }
            excite(push: push, pinch: pinch, h: h)
        }
        head = p; headSpeed = v; lastRadius = radius
    }

    /// Beschleunigung drückt Beulen in die Haut, Zupacken lässt sie zittern; danach schwingt sie aus.
    private mutating func excite(push: Point, pinch: Double, h: Double) {
        let a = simd_length(push), angle = a > 1 ? atan2(push.y, push.x) : 0
        let strength = 9.0 * a / (a + 22000) // gesättigt: Ein weiter Flug wabbelt nicht wilder als ein kurzer
        let grip = max(-1, min(1, pinch / 400)) * 2.2
        for i in waves.indices {
            let w = waves[i]
            var force: Point = w.value * (-w.omega * w.omega) - w.speed * (2 * w.damping * w.omega)
            force += Point(cos(w.n * angle), sin(w.n * angle)) * (strength * w.gain * 8)
            // Jede Beule bekommt beim Zupacken eine andere Richtung, sonst sähe es nach Stempel aus
            force += Point(cos(w.n * 1.9), sin(w.n * 1.9)) * (grip * w.gain * 14)
            waves[i].speed += force * h
            waves[i].value += waves[i].speed * h
        }
    }

    /// Ort im Schweif: 0 = Kopf, 1 = Ende. Weiche Kurve durch die Glieder.
    func point(_ share: Double) -> Point {
        guard !nodes.isEmpty else { return head }
        let s = max(0, min(1, share)) * Double(Self.links), i = min(Self.links - 1, Int(s)), t = s - Double(i)
        let a = joint(i - 1), b = joint(i), c = joint(i + 1), d = joint(i + 2)
        let m0: Point = (c - a) * 0.5, m1: Point = (d - b) * 0.5
        let t2 = t * t, t3 = t2 * t
        let near: Point = b * (2 * t3 - 3 * t2 + 1) + m0 * (t3 - 2 * t2 + t)
        let far: Point = c * (3 * t2 - 2 * t3) + m1 * (t3 - t2)
        return near + far
    }

    /// Glied `i` (0 = Kopf), weich auf seine größte Entfernung begrenzt.
    private func joint(_ i: Int) -> Point {
        guard i > 0 else { return head }
        let k = min(i, Self.links), most = Self.reachPerLink * Double(k), d = nodes[k - 1].at - head
        return head + d * (most / (most * most + simd_length_squared(d)).squareRoot())
    }

    /// Wie weit der Schweif gerade vom Kopf entfernt endet.
    var length: Double { simd_distance(joint(Self.links), head) }

    /// Faktor für den Abstand vom Mittelpunkt in Richtung `d`: über 1 eine Beule, unter 1 eine Delle.
    func skin(_ d: Point) -> Double {
        let l = simd_length(d)
        guard l > 1e-6 else { return 1 }
        // Vielfache des Winkels ohne Winkelfunktionen: (c, s) wiederholt mit sich selbst drehen
        let c = d.x / l, s = d.y / l
        var cn = c, sn = s, sum = 0.0
        for (i, w) in waves.enumerated() {
            (cn, sn) = (cn * c - sn * s, sn * c + cn * s)
            let phase = clock * (0.9 + 0.37 * Double(i)) + Double(i) * 2.1
            let idle = calm * 0.045 / Double(i + 1).squareRoot()
            sum += cn * (w.value.x + idle * cos(phase)) + sn * (w.value.y + idle * sin(phase))
        }
        return 1 + Self.deepestDent * tanh(sum / Self.deepestDent)
    }
}
