import Foundation
import simd

/// Wie lebendig der Schwarm wirkt, wenn er nicht tanzt (Einstellungen).
enum Liveliness: String, CaseIterable, Sendable {
    case ruhig, natuerlich, verspielt

    var label: String {
        switch self {
        case .ruhig: "Ruhig"
        case .natuerlich: "Natürlich"
        case .verspielt: "Verspielt"
        }
    }
    var detail: String {
        switch self {
        case .ruhig: "Fast nur eine Kugel, die leise atmet. Beim Nachdenken kreisen Ringe."
        case .natuerlich: "Atmet, streckt sich ab und zu, lehnt sich beim Zuhören vor und windet sich beim Nachdenken in sich hinein."
        case .verspielt: "Wie „Natürlich“, nur ausladender und öfter von selbst in Bewegung."
        }
    }
    /// Wie weit er sich bewegt.
    var strength: Float { switch self { case .ruhig: 0.4; case .natuerlich: 1; case .verspielt: 1.5 } }
    /// So viele Sekunden liegen zwischen zwei kleinen Handlungen.
    var pause: ClosedRange<Float> { switch self { case .ruhig: 200...400; case .natuerlich: 60...180; case .verspielt: 25...70 } }
}

extension Prefs {
    static var liveliness: Liveliness {
        get { UserDefaults.standard.string(forKey: "liveliness").flatMap(Liveliness.init) ?? .natuerlich }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "liveliness"); SwarmSignal.shared.liveliness = newValue }
    }
}

/// Der Körper außerhalb des Tanzes: atmet unregelmäßig, windet sich kaum merklich, tut in Ruhe selten etwas Kleines, lehnt sich beim
/// Zuhören vor, wickelt sich beim Nachdenken ein, schwingt beim Sprechen mit der Satzmelodie und wird müde, wenn lange niemand da ist.
/// Stillhalten gehört dazu: Meistens ist er einfach eine Kugel, die atmet.
struct SwarmLife: Sendable {
    /// Kleine Handlungen in Ruhe.
    enum Act: CaseIterable, Sendable {
        case stretch, look, curl, wriggle
        var length: Float { switch self { case .stretch: 5; case .look: 7; case .curl: 8; case .wriggle: 4 } }
    }
    /// Was er in diesem Bild mitbekommt.
    struct Senses {
        var mode = SwarmMode.idle
        var level: Float = 0, pitch: Float = 0
        var emotion = Emotion.neutral
        /// Wirkung des Gefühls bzw. der Tagesform.
        var feel = Emotion.Feel()
        /// Jemand ist da oder tut etwas (Geste, Blickziel, Gesicht).
        var company = false
        var idea = false, done = false, failed = false
        /// Er ist gerade anders beschäftigt (tanzt, zeigt eine Figur, ist fort).
        var busy = false
    }

    private(set) var body = SwarmBody()
    /// Größe (1 = normal), Verschiebung auf dem Bildschirm, wie nah er kommt, wie sehr seine Seiten hängen, Helligkeit.
    private(set) var size: Float = 1, shift = SIMD2<Float>(0, 0), near: Float = 0, hang: Float = 0, light: Float = 1
    /// Wohin er sich bei „umschauen“ dreht (0 = nirgends hin).
    private(set) var glance: Float = 0
    /// Müdigkeit (0 wach … 1 schläft).
    private(set) var sleep: Float = 0
    private(set) var act: Act?
    /// So lange war niemand da.
    private var alone: Float = 0
    static let sleepyAfter: Float = 8 * 60

    private var age: Float = 0, wait: Float = .random(in: 25...60), lastAct: Act?
    private var mixing: Float = .random(in: 0...100), pointing: Float = .random(in: 0...6.28)
    // Atem: jeder Zug hat seine eigene Länge und Tiefe
    private var breath: Float = 0, breathLength: Float = 4.5, breathDepth: Float = 1, untilDeep = 6, breathing: Float = 0.02
    // Nachdenken: zieht sich immer enger zusammen
    private(set) var tense: Float = 0
    private var eased: Float = 0
    // Sprechen: schwingt je Satzteil zu einer Seite, dazwischen ruht er
    private var voice: Float = 0, silent: Float = 1, side: Float = 1
    private var swing = SwarmEngine.Spring(), long = SwarmEngine.Spring(), slump = SwarmEngine.Spring()
    private var lastMode = SwarmMode.idle

    private static func ease(_ x: Float) -> Float { let c = max(0, min(1, x)); return c * c * (3 - 2 * c) }
    /// Weich an, halten, weich ab (0…1).
    private static func bump(_ x: Float, _ rise: Float = 0.35, _ fall: Float = 0.4) -> Float { ease(x / rise) * ease((1 - x) / fall) }

    mutating func step(_ dt: Float, _ s: Senses, _ how: Liveliness) {
        func follow(_ x: inout Float, _ goal: Float, _ rate: Float) { x += (goal - x) * (1 - exp(-dt * rate)) }
        let strong = how.strength, resting = s.mode == .idle

        // Anwesenheit: Nach langer Zeit allein wird er müde; kommt jemand, streckt er sich
        alone = s.company || !resting || s.busy || s.emotion != .neutral ? 0 : alone + dt
        let tired = alone > Self.sleepyAfter
        if !tired, sleep > 0.5, act == nil, resting, !s.busy { begin(.stretch) }
        sleep += max(-dt / 1.6, min(dt / 60, (tired ? 1 : 0) - sleep))

        // Kleine Handlungen
        if act != nil {
            age += dt
            if !resting || s.busy { age = max(age, act!.length * 0.6 ) }   // unterbrochen: gleich auslaufen lassen
            if age >= act!.length { act = nil; wait = .random(in: how.pause) }
        } else if resting, !s.busy, sleep < 0.3 {
            wait -= dt
            if wait <= 0 { begin(Act.allCases.filter { $0 != lastAct }.randomElement()!) }
        }
        let x = act.map { age / $0.length } ?? 0
        func doing(_ a: Act) -> Float { act == a ? Self.bump(x) : 0 }
        let stretching = doing(.stretch), looking = doing(.look), curling = doing(.curl), wriggling = doing(.wriggle)
        follow(&glance, looking * (x < 0.5 ? side : -side), 2.2)

        // Atem: ein, aus, kurz ruhen
        breath += dt / breathLength
        if breath >= 1 {
            breath = 0; untilDeep -= 1
            let calm: Float = 1 + 0.6 * sleep + (s.mode == .thinking ? 0.25 : 0)
            breathLength = .random(in: 3.8...5.6) * calm / max(0.7, min(1.4, s.feel.speed))
            breathDepth = .random(in: 0.75...1.15)
            if untilDeep <= 0 { untilDeep = .random(in: 6...12); breathDepth = 2.1; breathLength *= 1.45 }
        }
        let air = breath < 0.4 ? Self.ease(breath / 0.4) : 1 - Self.ease((breath - 0.4) / 0.45)
        let deep: Float = switch s.mode { case .idle: 0.026 + 0.014 * sleep; case .listening: 0.012; case .thinking: 0.014; case .speaking: 0.004 }
        follow(&breathing, deep, 2)

        // Nachdenken: windet sich langsam in sich hinein, beim Einfall löst es sich
        eased = s.idea ? 1.5 : max(0, eased - dt)
        if s.mode == .thinking, eased == 0 { follow(&tense, 1, 0.45) } else { follow(&tense, 0, 1.6) }
        if lastMode == .thinking, s.idea || s.mode != .thinking && eased == 0 { long.v += 0.35 * tense * strong }

        // Sprechen: Jeder Satzteil schwingt zu einer Seite, am Ende kommt er zur Mitte
        silent = s.mode == .speaking && s.level > 0.10 ? 0 : silent + dt
        if silent > 0.3, voice > 0.5 { voice = 0.49; side = -side }
        follow(&voice, silent < 0.3 ? 1 : 0, silent < 0.3 ? 5 : 3)
        swing.step(to: voice * side * (0.55 + 0.45 * max(-1, min(1, s.pitch))) * strong, dt: dt, omega: 3.2, zeta: 0.75)

        // Erledigt: reckt sich kurz. Fehler: sackt etwas zusammen und fängt sich
        if s.done { long.v += 0.9 * strong }
        if s.failed { slump.v += 1.5 * strong }
        // Haltung aus dem Gefühl: Freude streckt, Trauer und Sorge lassen hängen
        let (posture, droop, liveliness, gait) = Self.manner(s.emotion)
        let lifted = max(-1, min(1, s.feel.lift / 0.05))
        long.step(to: (posture + 0.12 * max(0, lifted)) * strong + stretching * (0.6 + 0.4 * strong), dt: dt, omega: 3, zeta: 0.7)
        slump.step(to: (droop + 0.3 * max(0, -lifted)) * min(1, strong) + 0.35 * sleep, dt: dt, omega: 2.6, zeta: 0.8)

        // Wie sehr und wie schnell er sich windet
        let part: Float = switch s.mode { case .idle: 0.17; case .listening: 0.07; case .thinking: 0.30 + 0.55 * tense; case .speaking: 0.10 + 0.14 * voice }
        let more = 0.40 * curling + 0.30 * wriggling + 0.25 * looking + 0.10 * stretching
        follow(&body.amount, min(1, (part * liveliness * (1 - 0.6 * sleep) + more) * strong), s.mode == .thinking ? 0.9 : 1.2)
        let pace: Float = switch s.mode { case .idle: 0.42; case .listening: 0.30; case .thinking: 0.95; case .speaking: 0.8 }
        follow(&rate, (pace + 1.7 * wriggling + 0.5 * curling + 0.6 * looking) * max(0.45, min(1.7, s.feel.speed)) * (1 - 0.5 * sleep), 1.2)
        body.wind = (body.wind + rate * dt).truncatingRemainder(dividingBy: 200 * .pi)

        // Welche Bewegungen: in Ruhe gleiten sie ineinander, im Gespräch gehört zu jedem Zustand eine
        mixing = (mixing + dt * 0.05).truncatingRemainder(dividingBy: 200 * .pi)
        func drift(_ k: Float) -> Float { 0.5 + 0.5 * sin(mixing * k + k * 9) }
        var goal: SIMD8<Float> = switch s.mode {
        case .idle: SIMD8(0.35 * drift(1), 0.25 * drift(0.7), 0.5 + 0.5 * drift(1.3), 0.6, 0.35 * drift(0.9), 0.4 * drift(1.1), 0, 0)
        case .listening: SIMD8(0, 0, 0.5, 0.4, 0.3, 0, 0, 0)
        case .thinking: SIMD8(0.15, 0.75, 0.25, 0, 0, 1, 0, 0)
        case .speaking: SIMD8(0.5, 0.1, 1, 0.2, 0.3, 0, 0, 0)
        }
        goal = goal * (1 - gait.max() * 0.5) + gait
        goal += SIMD8(0.9 * wriggling, 0.5 * curling, 0.6 * curling, 0.4 * stretching, 1.0 * looking, 1.0 * curling, 0, 0)
        body.gait += (goal - body.gait) * (1 - exp(-dt * 1.4))
        body.reach = 1.45   // die Kugel in Ruhe ist lockerer als die im Tanz
        pointing = (pointing + dt * 0.05).truncatingRemainder(dividingBy: 200 * .pi)
        body.point(pointing + 0.5 * swing.x, up: 0.75 * sin(pointing * 0.73))

        // Der Körper als Ganzes
        size = 1 + breathing * strong.squareRoot() * breathDepth * (air - 0.4) - 0.05 * sleep - 0.05 * curling * strong - 0.07 * tense * min(1, strong)
        follow(&lean, s.mode == .listening ? 0.14 : s.emotion == .zuneigung ? 0.10 : s.mode == .speaking ? 0.04 : 0, 2)
        near = lean * min(1.2, strong)
        shift = SIMD2(0.075 * swing.x + 0.05 * glance * strong, 0.035 * long.x - 0.06 * slump.x - 0.03 * sleep)
        hang = 0.30 * slump.x
        light = 1 - 0.30 * sleep
        lastMode = s.mode
    }

    private var rate: Float = 0.4, lean: Float = 0

    private mutating func begin(_ a: Act) { act = a; lastAct = a; age = 0; side = Bool.random() ? 1 : -1 }

    /// Haltung je Gefühl: gestreckt, hängend, wie bewegt, und die Bewegung, die dazugehört.
    private static func manner(_ e: Emotion) -> (Float, Float, Float, SIMD8<Float>) {
        switch e {
        case .neutral: (0, 0, 1, SIMD8(repeating: 0))
        case .freude: (0.15, 0, 1.7, SIMD8(0.7, 0, 0, 0.5, 0, 0, 0, 0))
        case .begeistert: (0.15, 0, 2.2, SIMD8(0.9, 0, 0.2, 0.6, 0.5, 0, 0, 0))
        case .ruhe: (0, 0, 0.7, SIMD8(0, 0, 0, 0.8, 0, 0, 0, 0))
        case .zuneigung: (0, 0, 1, SIMD8(0, 0, 0.8, 0.3, 0, 0, 0, 0))
        case .neugierig: (0.2, 0, 1.6, SIMD8(0, 0, 0.2, 0, 1, 0, 0, 0))
        case .ueberrascht: (0.4, 0, 0.5, SIMD8(0, 0, 0, 0.8, 0, 0, 0, 0))   // reckt sich und hält kurz still
        case .besorgt: (-0.15, 0.4, 1.1, SIMD8(0, 0.3, 0.7, 0, 0, 0.5, 0, 0))
        case .traurig: (-0.1, 1, 0.6, SIMD8(0, 0, 0.6, 0.3, 0, 0, 0, 0))
        }
    }

    /// Für ein Bild fertig gerechnet: Achsen im Raum des Schwarms, damit jeder Punkt nur noch gebogen werden muss.
    struct Pose {
        fileprivate var body: SwarmBody, size: Float, move: SIMD3<Float>, across: SIMD3<Float>, up: SIMD3<Float>, tall: Float, hang: Float
        func callAsFunction(_ v: SIMD3<Float>) -> SIMD3<Float> {
            var p = body.bend(v)
            // Strecken: höher und schmaler. Hängen: Die Seiten sinken, die Mitte bleibt
            let h = simd_dot(p, up), w = simd_dot(p, across)
            p = (p - up * h) * (1 - 0.45 * tall) + up * (h * (1 + tall) - hang * (w * w - 0.33))
            return p * size + move
        }
    }
    func pose(_ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>) -> Pose {
        Pose(body: body.turned(x, y, z), size: size, move: x * shift.x + y * shift.y + z * near, across: x, up: y,
             tall: max(-0.12, min(0.2, 0.15 * long.x)), hang: max(-0.2, min(0.45, hang)))
    }
}
