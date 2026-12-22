import Foundation
import simd

/// Wohin der Schwarm auf dem Bildschirm fliegt und wie er zupackt. Reine Rechnung ohne Fenster und Uhr –
/// Koordinaten wie bei CGEvent: globale Punkte, Ursprung oben links.
struct SwarmPilot {
    typealias Point = SIMD2<Double>

    enum Goal: Equatable {
        /// Element, das gleich angeklickt wird.
        case target
        /// Entlang einer Textzeile oder in Scrollrichtung streichen.
        case stroke
        /// Etwas festhalten und mitziehen.
        case carry
        /// Neben einer Rückfrage warten.
        case ask
        /// Neben dem letzten Ziel schweben, damit das Ergebnis sichtbar bleibt.
        case rest
        /// Zurück ins Eckfenster.
        case home
    }

    /// `grand`: der eine große Ring, wenn die Aufgabe geschafft ist.
    struct Ripple { var at: Point; var age: Double; var grand = false }

    /// Stimmung, die sich nur in der Farbe und einer kleinen Geste zeigt.
    enum Mood { case calm, asking, good, bad }

    /// Flug als Polynom fünften Grades: beginnt mit genau dem Tempo und der Beschleunigung, die gerade da sind, und kommt
    /// zur festen Zeit in Ruhe an. Ein neues Ziel mitten im Flug ergibt darum eine Kurve statt eines Knicks.
    private struct Flight {
        let from, to, velocity, acceleration, bow: Point
        var age = 0.0
        let duration: Double

        init(from: Point, to: Point, velocity: Point, acceleration: Point, bow: Point, duration: Double) {
            self.from = from; self.to = to; self.velocity = velocity; self.bow = bow; self.duration = duration
            // Sehr harte Beschleunigung nur gedeckelt übernehmen, sonst schwingt die Kurve weit aus
            let a = simd_length(acceleration), most = 4 * (simd_distance(from, to) + 60) / (duration * duration)
            self.acceleration = a > most ? acceleration * (most / a) : acceleration
        }

        private var c: (Point, Point, Point, Point, Point) {
            let v = velocity * duration, a = acceleration * (duration * duration), d = to - from
            let c2: Point = d * 10.0 - v * 6.0 - a * 1.5
            let c3: Point = v * 8.0 + a * 1.5 - d * 15.0
            let c4: Point = d * 6.0 - v * 3.0 - a * 0.5
            return (v, a * 0.5, c2, c3, c4)
        }

        func at(_ t: Double) -> (Point, Point) {
            let u = min(1, t / duration)
            if u >= 1 { return (to, .zero) }
            let c = c, w = u * (1 - u)
            var p: Point = c.3 + c.4 * u
            p = c.2 + p * u
            p = c.1 + p * u
            p = c.0 + p * u
            p = from + p * u + bow * (64 * w * w * w)
            var v: Point = c.3 * 4.0 + c.4 * (5 * u)
            v = c.2 * 3.0 + v * u
            v = c.1 * 2.0 + v * u
            v = c.0 + v * u + bow * (192 * w * w * (1 - 2 * u))
            return (p, v / duration)
        }

        func acceleration(at t: Double) -> Point {
            let h = duration * 0.002
            return (at(min(t + h, duration)).1 - at(max(0, t - h)).1) / (min(t + h, duration) - max(0, t - h))
        }
    }

    /// Ein laufender Strich.
    private struct Run { let from, to: Point; let duration: Double; var age = 0.0 }

    private(set) var position: Point
    private(set) var velocity = Point.zero
    private var acceleration = Point.zero
    private(set) var goal = Goal.rest
    private(set) var ripples: [Ripple] = []
    /// Radius des Körpers in Punkten.
    private(set) var radius = 6.0
    private var radiusSpeed = 0.0
    /// Streckung des Körpers als Achse (cos 2θ, sin 2θ) · Stärke; negativ gegenüber der Flugachse = gestaucht. Die Fläche bleibt etwa gleich.
    private(set) var stretch = Point.zero
    private var stretchSpeed = Point.zero
    private var hover = 0.0, hoverSpeed = 0.0
    private var hop = 0.0, hopSpeed = 0.0
    private var sag = 0.0
    /// Womit er zuletzt beschäftigt war.
    private var focus: Point?
    private var flight: Flight?
    private var tapsLeft = 0
    private var tapWait = 0.0
    private var squeeze = 0.0
    private var idleAge = 0.0
    private var clock = 0.0
    /// Schon bekanntes nächstes Ziel, solange der laufende Klick noch zu sehen sein soll.
    private var next: Point?
    /// Strich, der nach der Ankunft beginnt.
    private var stroke: (to: Point, duration: Double)?
    private var run: Run?
    private var held: Point?
    /// Letzter Ort und Tempo des Punktes, dem er gerade folgt.
    private var aim: Point?
    private var aimSpeed = Point.zero
    /// Nach einem Ergebnis: noch kurz zeigen, dann heim.
    private var leave: (home: Point, wait: Double)?
    private(set) var mood = Mood.calm
    private var shudder = 0.0, shudderAge = 0.0
    /// „Bewegung reduzieren“: kein Flug, der Schwarm erscheint am Ziel.
    var still = false
    /// Zählt Ortswechsel ohne Flug – die Anzeige blendet dann neu ein.
    private(set) var jumps = 0

    static let rippleLife = 0.45
    private static let restOffset = Point(44, -38)

    init(at p: Point) { position = p }

    /// Ziel des laufenden Flugs bzw. der jetzige Ort.
    var destination: Point { flight?.to ?? run?.to ?? position }
    var isFlying: Bool { flight != nil || run != nil }
    var isTapping: Bool { tapsLeft > 0 }
    /// Am Ziel angekommen (die letzten Prozent des Ausschwingens zählen schon).
    func isTouching(_ p: Point) -> Bool { goal == .target && simd_distance(destination, p) < 3 && arrived }
    var isHome: Bool { goal == .home && flight == nil }

    private var arrived: Bool { flight.map { $0.age >= $0.duration * 0.85 } ?? true }

    /// Kurz und bei weiten Wegen nur wenig länger – der echte Klick soll kaum warten.
    static func duration(for distance: Double) -> Double { min(0.34, max(0.14, 0.13 + distance / 7000)) }

    mutating func fly(to p: Point) {
        guard p.x.isFinite, p.y.isFinite else { return }
        if goal == .target, simd_distance(destination, p) < 3 { next = nil; return }
        if tapsLeft > 0 || stroke != nil { next = p; return }
        start(to: p, goal: .target)
    }

    mutating func tap(at p: Point, count: Int = 1) {
        guard p.x.isFinite, p.y.isFinite else { return }
        // Der echte Klick ist schon geschehen: Ein noch nicht gezeigter älterer Klick wird verworfen, nicht nachgeholt
        if goal != .target || simd_distance(destination, p) >= 3 {
            tapsLeft = 0
            start(to: p, goal: .target)
        }
        next = nil; stroke = nil
        tapsLeft = max(1, count)
        tapWait = 0
    }

    mutating func goHome(to p: Point) {
        next = nil; tapsLeft = 0; stroke = nil; leave = nil; mood = .calm
        start(to: p, goal: .home, slower: 1.8)
    }

    /// Von `a` nach `b` streichen (Tippen, Scrollen) – vorher hinfliegen, falls noch nicht dort.
    mutating func sweep(from a: Point, to b: Point, duration: Double) {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return }
        next = nil; tapsLeft = 0
        if simd_distance(destination, a) >= 3 || goal != .target { start(to: a, goal: .target) }
        stroke = (b, max(0.1, duration))
    }

    /// Kurzes Zucken ohne Ring, z. B. bei einem Tastendruck.
    mutating func pulse() { squeeze = max(squeeze, 0.7); idleAge = 0 }

    /// Festhalten und dem Mauszeiger folgen, bis `release`.
    mutating func carry(at p: Point) {
        guard p.x.isFinite, p.y.isFinite else { return }
        if held == nil { squeeze = 1; ripples.append(Ripple(at: p, age: 0)); aim = nil; aimSpeed = .zero }
        next = nil; tapsLeft = 0; stroke = nil; run = nil; flight = nil; leave = nil
        goal = .carry; mood = .calm; idleAge = 0
        held = p
    }

    mutating func release() {
        guard let p = held else { return }
        held = nil; goal = .target; idleAge = 0
        ripples.append(Ripple(at: p, age: 0))
        start(to: p, goal: .target) // Restschwung fließt aus
    }

    mutating func ask(at p: Point) {
        guard p.x.isFinite, p.y.isFinite else { return }
        next = nil; tapsLeft = 0; stroke = nil; held = nil
        start(to: p, goal: .ask, slower: 1.6)
        mood = .asking
    }

    mutating func answered() {
        guard goal == .ask else { return }
        goal = .rest; mood = .calm; idleAge = 0
    }

    /// Ein Schritt hat nicht geklappt: kurz schaudern, dann geht es weiter.
    mutating func stumble() { shudder = 1; shudderAge = 0; mood = .bad; idleAge = 0 }

    /// Aufgabe zu Ende. nil = ohne Urteil (z. B. gestoppt).
    mutating func finish(success: Bool?, home: Point) {
        guard goal != .home else { return }
        next = nil; held = nil
        guard let success else { return goHome(to: home) }
        leave = (home, success ? 0.55 : 0.7)
        if success { mood = .good } else { stumble() }
    }

    private mutating func start(to p: Point, goal g: Goal, slower: Double = 1) {
        let d = p - position, dist = simd_length(d), speed = simd_length(velocity)
        goal = g; idleAge = 0; run = nil
        if g != .rest { leave = nil; mood = .calm }
        if g == .target { focus = p }
        if still, dist > 0.5 {
            position = p; velocity = .zero; acceleration = .zero; flight = nil; jumps += 1
            return
        }
        guard dist > 0.5 || speed > 30 else { flight = nil; velocity = .zero; return }
        // Bögen: aus der Ruhe leicht nach oben gewölbt; ist noch Schwung da, formt der die Kurve von selbst
        var side = dist > 0.5 ? Point(d.y, -d.x) / dist : .zero
        if side.y > 0 { side = -side }
        flight = Flight(from: position, to: p, velocity: velocity, acceleration: acceleration, bow: side * min(70, dist * 0.13) / (1 + speed / 500),
                        duration: Self.duration(for: dist) * slower)
        // Ausholen: Der Körper duckt sich in Flugrichtung, bevor er sich streckt. Die Bahn selbst wartet darauf nicht.
        if dist > 60, speed < 200 {
            stretchSpeed -= Self.axis(d) * min(9, dist / 50)
            radiusSpeed -= min(70, dist / 6)
        }
    }

    /// Achse einer Richtung: Hin und zurück sind gleich, und sie lässt sich ohne Sprung überblenden.
    private static func axis(_ d: Point) -> Point {
        let l = simd_length_squared(d)
        return l < 1e-9 ? .zero : Point(d.x * d.x - d.y * d.y, 2 * d.x * d.y) / l
    }

    /// Bewegungsregeln: Ausholen vor dem Start, weiches Beschleunigen und Bremsen auf Bögen, Strecken im Flug und Stauchen beim
    /// Ankommen, Nachschwingen der Teilchen, Atmen und kleine Blicke in Ruhe. Ort und Geschwindigkeit machen dabei nie einen Sprung.
    mutating func step(dt rawDt: Double) {
        let dt = min(max(rawDt, 0), 0.05)
        guard dt > 0 else { return }
        clock += dt
        let speedBefore = velocity

        if let h = held {
            follow(h, dt: dt)
        } else if var r = run {
            r.age += dt
            let u = min(1, r.age / r.duration)
            // Gleichmäßig wie eine schreibende Hand, nur an den Enden weich
            follow(r.from + (r.to - r.from) * (0.65 * u + 0.35 * u * u * (3 - 2 * u)), dt: dt)
            run = r
            if u >= 1, simd_distance(position, r.to) < 0.05, simd_length(velocity) < 5 { position = r.to; velocity = .zero; run = nil }
        } else if var f = flight {
            f.age += dt
            (position, velocity) = f.at(f.age)
            flight = f.age >= f.duration ? nil : f
        } else {
            velocity = .zero
        }
        if let f = flight { acceleration = f.acceleration(at: f.age) }
        else if held != nil || run != nil { acceleration = (velocity - speedBefore) / dt }
        else { acceleration = .zero }

        if tapsLeft > 0, arrived {
            tapWait -= dt
            if tapWait <= 0 {
                tapsLeft -= 1
                tapWait = 0.12
                squeeze = 1
                ripples.append(Ripple(at: destination, age: 0))
            }
        }
        squeeze *= exp(-dt * 11)
        shudder *= exp(-dt * 6)
        shudderAge += dt
        if mood == .bad, shudder < 0.03, leave == nil { mood = .calm }
        for i in ripples.indices { ripples[i].age += dt }
        ripples.removeAll { $0.age > Self.rippleLife * ($0.grand ? 1.6 : 1) }

        // Aus dem Anflug fließend in den Strich, ohne vorher stehen zu bleiben
        if let s = stroke, tapsLeft == 0, held == nil, goal == .target, arrived {
            stroke = nil
            if !still {
                run = Run(from: destination, to: s.to, duration: s.duration)
                flight = nil; goal = .stroke; idleAge = 0; aim = nil; aimSpeed = .zero
            }
        }
        if flight == nil, run == nil, tapsLeft == 0, held == nil {
            idleAge += dt
            if var l = leave {
                if mood == .good, l.wait == 0.55 {
                    ripples.append(Ripple(at: position, age: 0, grand: true))
                    if !still { hopSpeed = -190; stretchSpeed.x -= 7 } // Freudensprung: kurz in die Höhe strecken
                }
                l.wait -= dt
                leave = l
                if l.wait <= 0 { goHome(to: l.home) }
            } else if let n = next, idleAge > 0.1 { next = nil; start(to: n, goal: .target) }
            // Klick ausklingen lassen, dann zur Seite treten
            else if goal == .target || goal == .stroke, idleAge > (ripples.isEmpty ? 0.8 : 0.35) { start(to: position + Self.restOffset, goal: .rest, slower: 3.4) }
        }
        animateBody(dt)
    }

    /// Einem bewegten Punkt mit weicher Feder folgen; dessen Tempo zählt mit, darum bleibt der Schwarm nicht zurück.
    private mutating func follow(_ p: Point, dt: Double) {
        let raw = aim.map { (p - $0) / dt } ?? .zero
        aim = p
        aimSpeed += (raw - aimSpeed) * (1 - exp(-dt * 40))
        let w = 42.0, n = 4, h = dt / Double(n)
        for k in 1...n {
            let target = p - aimSpeed * (dt - Double(k) * h)
            let force: Point = (target - position) * (w * w) + (aimSpeed - velocity) * (2 * w)
            velocity += force * (h / (1 + 2 * w * h))
            position += velocity * h
        }
    }

    /// Alles, was nur den Körper betrifft: Größe, Streckung, Schweben, Sprung. Lauter Federn, in kleinen Schritten gerechnet,
    /// damit es bei 60 und 120 Bildern pro Sekunde gleich aussieht.
    private mutating func animateBody(_ dt: Double) {
        let breath = still ? 0 : 0.035 * sin(clock * 2.1) + 0.018 * sin(clock * 3.37 + 1)
        let wanted: Double = switch goal {
        case .target: mood == .good && flight == nil ? 26 : (flight == nil ? 13 : 18) * (1 - 0.62 * squeeze)
        case .stroke: 12 * (1 - 0.4 * squeeze) * (1 + 0.05 * sin(clock * 13))
        case .carry: 12 * (1 - 0.4 * squeeze)
        case .ask: 22 * (1 + breath * 1.3)
        case .rest: mood == .good ? 29 : 23 * (1 - 0.35 * squeeze) * (1 + breath)
        case .home: 14
        }
        let quick = !(goal == .rest || goal == .home || goal == .ask || mood == .good)
        let omega = quick ? 34.0 : 13.0, damping = quick ? 0.55 : 0.62
        let speed = simd_length(velocity)
        let pull = still ? Point.zero : Self.axis(velocity) * (0.42 * speed / (speed + 700))
        let hovering = goal == .rest || goal == .ask, sagging = mood == .bad ? 5.0 : 0
        let n = max(1, Int((dt * 240).rounded(.up))), h = dt / Double(n)
        for _ in 0..<n {
            radiusSpeed += (omega * omega * (wanted - radius) - 2 * damping * omega * radiusSpeed) * h
            radius += radiusSpeed * h
            // Unterdämpft: Nach dem Bremsen schwingt die Streckung kurz ins Stauchen durch
            let bendForce: Point = (pull - stretch) * 900.0 - stretchSpeed * 25.2
            stretchSpeed += bendForce * h
            stretch += stretchSpeed * h
            hopSpeed -= (hop * 289.0 + hopSpeed * 13.6) * h
            hop += hopSpeed * h
            // Schweben setzt langsam ein und klingt schnell aus
            let hoverForce: Double = hovering ? (1 - hover) * 9 - hoverSpeed * 6 : -hover * 400 - hoverSpeed * 40
            hoverSpeed += hoverForce * h
            hover += hoverSpeed * h
            sag += (sagging - sag) * (1 - exp(-h * 9))
        }
        if radius < 3 { radius = 3; radiusSpeed = max(0, radiusSpeed) }
        let l = simd_length(stretch)
        if l > 0.5 { stretch *= 0.5 / l }
    }

    /// Eigenleben neben der Bahn: Treiben beim Warten, Zittern bei Fehlern, Freudensprung. Klingt ab, bevor es ums Treffen geht.
    var drift: Point {
        if still { return .zero }
        // Frequenzen ohne gemeinsamen Takt, damit sich nichts sichtbar wiederholt
        let fx: Double = sin(clock * 0.83) * 3.4 + sin(clock * 1.61 + 2) * 1.3
        let fy: Double = sin(clock * 0.67 + 1) * 3 + sin(clock * 1.37) * 1.2
        var float = Point(fx, fy)
        // Ab und zu ein kleiner Blick zu dem, womit er zuletzt beschäftigt war
        let since = (idleAge - 2.2).truncatingRemainder(dividingBy: 5.3)
        if goal == .rest, let focus, since > 0, since < 1.3 {
            let to = focus - position, d = simd_length(to), s = sin(.pi * since / 1.3)
            if d > 1 { float += to / d * (7 * s * s) }
        }
        return float * hover + Point(sin(shudderAge * 38) * 5 * shudder, sag + hop)
    }
}
