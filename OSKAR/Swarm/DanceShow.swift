import Foundation
import simd

/// Wie der Schwarm gerade tanzt. Meist bleibt er eine lebendige Kugel (`orb` … `storm`), selten wächst eine Figur aus ihr heraus.
enum DanceFormation: Int, CaseIterable, Sendable {
    case orb, flock, tide, bloom, orbit, streamers, split, storm
    case coil, knot, evert, braid, swirl, tangle
    case galaxy, helix, ring, aurora, couple, blossom, vortex, infinity, heart

    /// Eine Figur statt einer Bewegung der Kugel.
    var isFigure: Bool { rawValue >= Self.galaxy.rawValue }

    /// Der Schwarm windet sich in sich selbst: Stränge gleiten durch- und umeinander, der Umriss bleibt die Kugel.
    var isWinding: Bool { rawValue >= Self.coil.rawValue && !isFigure }

    /// Wie viel Antrieb zu ihr passt (0 = ruhig, 1 = wild).
    var energy: Float {
        switch self {
        case .tide: 0.15
        case .bloom: 0.3
        case .orbit: 0.5
        case .split: 0.55
        case .streamers: 0.68
        case .storm: 0.92
        case .swirl: 0.2
        case .coil: 0.32
        case .evert: 0.45
        case .braid: 0.55
        case .knot: 0.66
        case .tangle: 0.82
        case .aurora: 0.12
        case .blossom: 0.25
        case .heart: 0.3
        case .flock: 0.35
        case .galaxy: 0.42
        case .infinity: 0.5
        case .couple: 0.55
        case .helix: 0.65
        case .ring: 0.72
        case .orb: 0.75
        case .vortex: 0.9
        }
    }
}

/// Womit der Nutzer den Tanz bestimmt.
enum DanceStyle: String, CaseIterable, Sendable {
    case auto, flowing, groove, spectacle
}

/// Die Choreografie: Der Schwarm tanzt im Takt als lebendige Kugel, zieht sich vor Höhepunkten zusammen und explodiert.
///
/// Kein Klang stößt den Körper einzeln an – das zappelte. Bewegung entsteht aus der fortlaufend gezählten Musikzeit, also aus
/// Schlägen, Takten und Phrasen; was gerade zu hören ist, bestimmt nur, wie kräftig sie ausfällt. Weil der Takt vorausberechnet
/// ist, fällt der Höhepunkt jeder Welle auf den Schlag, obwohl sie weich anläuft. Nur ein echter Drop löst sofort etwas aus.
///
/// Neben den Punkten der Kugel tanzt feiner Staub mit (`dust`), den der Renderer zusätzlich zeichnet.
struct DanceShow {
    /// Einstellungen für dieses Bild.
    struct Options: Sendable, Equatable {
        var style = DanceStyle.auto
        var specials = true
        /// Zweite Farbe passend zur Stimmung.
        var colors = true
    }

    private struct Dancer {
        /// Platz in der Reihe (0…1) und feste Zufallswerte.
        let u: Float, a: Float, b: Float, c: Float
        let home: SIMD3<Float>
        /// Abweichung vom Platz und ihre Geschwindigkeit: Eine Explosion schleudert sie weg, eine weiche Feder holt sie zurück.
        var off = SIMD3<Float>(repeating: 0), vel = SIMD3<Float>(repeating: 0)
        var pos = SIMD3<Float>(repeating: 0), light: Float = 0
        /// Läuft dem Punkt hinterher – dazwischen liegt seine Lichtspur.
        var tail = SIMD3<Float>(repeating: 0)
        /// Platz in der Choreografie im letzten Bild und wie schnell er wanderte – für nahtlose Anschlüsse.
        var goal = SIMD3<Float>(repeating: 0), flow = SIMD3<Float>(repeating: 0)
    }

    let count: Int
    private var dancers: [Dancer]
    var total: Int { dancers.count }

    /// Wie sehr gerade getanzt wird (0…1).
    private(set) var amount: Float = 0
    /// Lichtkern: Verschiebung, Leuchten, Größe.
    private(set) var shift = SIMD2<Float>(0, 0)
    private(set) var shine: Float = 0
    private(set) var coreSize: Float = 1
    /// Druckwellen (Alter in Sekunden, Stärke).
    private(set) var waves: [(age: Float, size: Float, life: Float)] = []
    /// Zweite Farbe: gleitet mit der Stimmung des Songs.
    private(set) var accent = Persona.RGB(r: 0.72, g: 0.58, b: 1)
    private var mix = MoodMix(single: .elegant), mood = DanceMood(MoodMix(single: .elegant))

    // Musikzeit
    private(set) var beats: Double = 0
    private var shiftToBar = 0
    private var sceneStart = 0.0, sceneAge: Float = 0, sceneBeats = 32.0
    private(set) var formation = DanceFormation.orb
    private var previous = DanceFormation.orb
    private var morph: Float = 1, morphTime: Float = 1.6
    private var played: [DanceFormation] = []
    /// Wechsel seit der letzten Figur.
    private var plain = 0
    private var shown: [DanceFormation] = []
    private var lastDrop: Float = 99, lastMoves: SignatureMoves?

    // Wiedererkennen: Jeder Abschnitt des Songs hat seine Bewegung; kehrt er wieder, kehrt sie größer wieder
    private var section: DanceSection?
    private var homes: [Int: DanceFormation] = [:]
    /// Welcher Abschnitt zuletzt auf welchen folgte.
    private var followed: [Int: Int] = [:]
    /// Bewegung, die zum nächsten Takt wiederkommt; `turning`: Ein erkannter Abschnitt hat den Wechsel dorthin vorgezogen.
    private var recalled: DanceFormation?, turning = false
    private var growth: Float = 1

    // Weiche Größen
    private var spin: Float = 0, spinRate: Float = 0.8, phase: Float = 0
    private(set) var gather: Float = 0
    private var twist: Float = 0
    private var kickGoal: Float = 0.3, kick: Float = 0.3, loud: Float = 0.5, drive: Float = 0.5, voice: Float = 0, bass: Float = 0, resting: Float = 0
    private var spark: Float = 0, sparkGoal: Float = 0
    private var stiff: Float = 5, flash: Float = 0
    /// Tempo der laufenden Explosion: 1 bei rund 130 Schlägen je Minute, langsame Songs öffnen sich breiter, schnelle knallen.
    private var burstPace: Float = 1
    private var lastHit = -Double.infinity
    private var restTime: Float = 0

    // Der Schwarm als ein Lebewesen: sieben Arten sich zu winden, die ineinander übergehen; welche, wie stark und wie fein, sagt die Musik
    private(set) var winding = DanceWinding()
    private var form = SwarmBody(amount: 1), windRate: Float = 1.5, wander: Float = 0

    // Körper im Takt: Normalerweise wiegt und windet er sich in einem Zug. Nur als seltener Modus (`crisp`) tanzt er abgesetzt:
    // zwischen den Schlägen schnell, auf dem Schlag kommt er an und ruht kurz
    /// Wie abgesetzt er gerade tanzt (0 = fließend … 1 = Stopp auf jedem Schlag), bis wann, und Wechsel seit dem letzten Mal.
    private(set) var crisp: Float = 0
    private var crispEnd = -Double.infinity, sinceCrisp = 0
    /// Stand des fließenden Wiegens (0…1).
    private var rock: Float = 0
    /// Musikzeit des Körpers in Schlägen: ein wenig voraus und von Takt zu Takt um Millisekunden verschoben.
    private var body: Double = 0, sway: Float = 0
    /// Wann dieser Song anfing – ab da zählen seine Eigenheiten.
    private var opening = 0.0
    /// Kraft dieses und des nächsten Schlags; sie wechselt nur dort, wo der Puls gerade null ist.
    private var stroke: (now: Float, next: Float) = (1, 1), strokeBeat = Int.min
    /// Landungen links und rechts: die letzte, die nächste, die übernächste; `swing`: Weg dazwischen (0…1).
    private var land = SIMD3<Float>(-1, 1, -1), swing: Float = 0, half = false
    /// Ruhige Stellen: wie ruhig (0…1) und ob er dort eher glimmt (1) oder eher fließt (0) – das entscheidet, was gerade spielt.
    private(set) var lull: Float = 0
    private(set) var ember: Float = 0.5
    /// Stand des Glimmens (0…1): ein Lichtpuls alle zwei oder vier Schläge.
    private var pulse: Float = 0
    /// Bewegungstempo in diesem Bild und wie weit er in einem Break zur Ruhe gekommen ist.
    private var pace: Float = 1, still: Float = 0, breathing: Float = 0
    private var energy: Float = 0.6, dip: Float = 0, aside: Float = 1
    /// Ausatmen nach einem Ausbruch: eine weiche Feder schwingt über, sinkt ein und fängt sich.
    private var sigh: Float = 0, sighing: Float = 0
    /// Stille: Er hat innegehalten (`hushed`) und nach einem Moment losgelassen (`settledDown`).
    private var hushed = false, settledDown = false, hush: Float = 0, waking: Float = 0

    /// Wer führt, wer begleitet, wie einig sich alle sind.
    private(set) var roles = DanceRoles()

    // Übergänge: Ein neuer Song übernimmt den laufenden Tanz, statt ihn neu anzufangen
    private var bounce: Float = 1, lift: Float = 0
    private var facing: Float = 1, heading: Float = 1, lobes: Float = 5
    private var hz: Float = 1.6, fade: Float = 0, silence: Float = 0, settled = false
    /// 2 = der Platz springt in diesem Bild, 1 = im Bild danach noch das Tempo angleichen.
    private var join = 0

    // Für dieses Bild
    private var moves = SignatureMoves()
    private var swell: Float = 0, size: Float = 1, lean: (c: Float, s: Float) = (1, 0)
    private var weight: Float = 0
    /// Verschiebung der äußeren Punkte: Der Kern geht voran, sie folgen.
    private var trailing = SIMD2<Float>(0, 0)

    init(count: Int, dust: Int = 0) {
        self.count = count
        func make(_ i: Int, _ n: Int, _ o: Double) -> Dancer {
            let k = Double(i) + o
            let y = 1 - 2 * (Float(i) + 0.5) / Float(n), r = max(0, 1 - y * y).squareRoot(), t = Float((k * 2.399963).truncatingRemainder(dividingBy: 2 * .pi))
            // Feste, aber unregelmäßige Werte: Regelmäßige Folgen bilden sichtbare Streifen
            func chance(_ salt: UInt64) -> Float {
                var z = (UInt64(k) &+ salt) &* 0x9E37_79B9_7F4A_7C15
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
            }
            return Dancer(u: (Float(i) + 0.5) / Float(n), a: chance(1 << 32), b: chance(2 << 32), c: chance(3 << 32),
                          home: SIMD3(cos(t) * r, y, sin(t) * r))
        }
        dancers = (0..<count).map { make($0, count, 0) } + (0..<dust).map { make($0, dust, 10_000) }
    }

    private static func ease(_ x: Float) -> Float { let c = max(0, min(1, x)); return c * c * (3 - 2 * c) }
    /// Welle mit Höhepunkt genau auf dem Schlag, überall weich.
    private static func wave(_ x: Float) -> Float { let c = 0.5 + 0.5 * cos(2 * .pi * x); return c * c }
    private func follow(_ x: inout Float, _ goal: Float, _ dt: Float, _ up: Float, _ down: Float) { x += (goal - x) * (1 - exp(-dt * (goal > x ? up : down))) }

    /// `frame` ist nil, wenn nichts zu hören ist; `w`: wie sehr der Schwarm gerade Zeit zum Tanzen hat (beim Sprechen 0).
    mutating func step(dt: Float, _ d: DanceFrame?, weight w: Float, options: Options = Options()) {
        weight = w
        if d != nil, amount < 0.01 { begin(d!, options) }
        // Kurze Stille zwischen zwei Liedern überbrückt er schwebend; erst danach kehrt er langsam zur Kugel zurück
        silence = d == nil ? silence + dt : 0
        fade += ((silence > 2 ? -1 / 2.6 : 1 / 1.8) - fade) * (1 - exp(-dt * 4))
        amount = max(0, min(1, amount + fade * dt))
        guard amount > 0 else { fade = 0; return }

        // Was zu hören ist – alles stark geglättet, damit nichts zappelt
        // Ohne bekannten Song (Wert 0) gelten die Moves des vorigen, bis die neuen feststehen
        if let m = d?.moves, m.mix != 0 { moves = m }
        let c = d?.character ?? DanceCharacter()
        let pushy = options.style == .flowing ? -0.3 : options.style == .spectacle ? 0.3 : Float(0)
        // Vom neuen Song sind die ersten Sekunden noch kein Maßstab: so lange gilt, was war
        if c.known >= 0.6 { settled = true }
        let heard = c.known >= 0.6 || !settled
        let fresh = d.flatMap { $0.mood ?? (heard ? c.mood(bpm: $0.bpm) : nil) } ?? mix
        if !fresh.parts.elementsEqual(mix.parts, by: { $0.mood == $1.mood && $0.share == $1.share }) {
            mix = fresh; mood = DanceMood(fresh)
            // Schlägt der Song laut Verlauf um, kommt zum nächsten Takt eine neue Bewegung
            if d?.mood != nil { sceneBeats = min(sceneBeats, max(1, beats + Double(shiftToBar) - sceneStart + 2)) }
        }
        let tint = Float(1 - exp(-dt * 0.9))
        accent = accent.mix(mood.color, Double(tint))
        // Stimmung laut Titel und Klang zählen gleich viel; ist nur der Klang bekannt, steckt sie schon darin
        let sound = d != nil && heard ? c.drive(bpm: d?.bpm) : drive - pushy
        let felt = d?.mood == nil ? sound : 0.5 * sound + 0.5 * mood.energy
        follow(&drive, max(0, min(1, felt + pushy)), dt, 0.6, 0.6)
        follow(&bounce, mood.bounce, dt, 0.9, 0.9); follow(&lift, mood.lift, dt, 0.7, 0.7)
        follow(&loud, d?.loud ?? 0.3, dt, 1.5, 0.8)
        follow(&voice, min(1, (d?.vocals ?? 0) * 1.3), dt, 1.5, 1)
        follow(&bass, d?.low ?? 0, dt, 2, 1.2)
        follow(&energy, d?.energy ?? 0.6, dt, 1.6, 0.8)
        let rests = d?.resting == true
        // Im Break lässt er den Puls los und schwebt etwas langsamer, bleibt aber deutlich in Bewegung; Spannung oder ein Schlagzeug, das doch noch spielt, weckt ihn langsam, ein Drop sofort
        let calm = rests ? (1 - Self.ease(((d?.tension ?? 0) - 0.2) * 2)) * (1 - Self.ease((d?.drums ?? 0) * 5 - 1)) : 0
        // Blendet der Song aus, wird er mit ihm langsamer und kleiner; ist nichts mehr zu hören, rollt er in gut einer Sekunde aus
        let quiet = d?.hush ?? 99, ebb = d?.ebb ?? 0, silent = quiet > 0.25
        follow(&hush, silent ? 1 : 0.7 * ebb, dt, 2, 1.2)
        // Nach einer Lücke kennt er das neue Tempo erst nach ein paar Sekunden: So lange bewegt er sich nur verhalten
        waking = silent ? (quiet > 0.8 ? 1 : waking) : d?.beat != nil ? 0 : max(0, waking - dt / 6)
        let goal = max((0.15 + 0.4 * ember) * calm, 0.3 * ember * lull, 0.85 * ebb, silent ? 1 : waking > 0 ? 0.55 : 0)
        follow(&still, goal, dt, silent || ebb > 0.1 ? 2.2 : 2, d?.dropAge != nil ? 7 : 1.6)
        follow(&resting, rests || d == nil ? 1 : 0, dt, 1.6, d?.dropAge != nil ? 6 : 2.5)
        // Wenige, lang stehende Klänge glimmen; Melodie, Läufe und Gesang fließen. Dazu hat jeder Song eine eigene Neigung
        follow(&lull, d == nil ? 0 : max(resting, Self.ease((0.52 - energy) / 0.22)) * (1 - hush), dt, 1.2, d?.dropAge != nil ? 5 : 1.5)
        let own = Float((moves.mix >> 23) & 0xFF) / 255 - 0.5
        let sparse = 0.95 - 0.28 * winding.notes - 0.6 * voice - 0.35 * (d?.tension ?? 0) + 0.35 * own
        follow(&ember, Self.ease(sparse), dt, 0.6, 0.6)
        restTime = rests ? restTime + dt : 0
        var fresher: [DanceHit] = []
        for h in d?.hits ?? [] where h.at > lastHit {
            lastHit = h.at; fresher.append(h)
            if h.kind == .kick { kickGoal += (h.strength - kickGoal) * 0.3 }
            if h.kind == .hat || h.kind == .snare { sparkGoal = max(sparkGoal, h.strength) }
        }
        kickGoal *= exp(-dt * (rests ? 1.5 : 1 / 6)); follow(&kick, kickGoal, dt, 6, 6)
        sparkGoal *= exp(-dt * 6); follow(&spark, sparkGoal, dt, 14, 5)
        winding.listen(dt, d, new: fresher, sound: heard ? c : nil, drive: drive, loud: loud, voice: voice, resting: resting,
                       scale: options.style == .flowing ? 0.88 : options.style == .spectacle ? 1.12 : 1)

        count(dt, d)
        let meter = Double(max(2, d?.meter ?? 4))
        direct(dt, d, meter, options)
        let cut = d?.beat != nil && !rests && gather < 0.3 && beats + Double(shiftToBar) < crispEnd
        follow(&crisp, cut ? 1 : 0, dt, 2, 1.5)
        roles.crisp = crisp
        roles.step(dt, d, new: fresher, now: beats + Double(shiftToBar), beats: beats, meter: meter, hz: hz, moves: moves, side: facing, gather: gather, still: still, figure: formation.isFigure)
        tread(dt, d, meter, options)

        // Drehung: eine Runde in acht, sechzehn oder zweiunddreißig Schlägen, je nach Antrieb – gleitet in neue Tempi
        let wish = (3.4 + 7 * (1 - drive)) * (1 + 0.25 * resting)
        let turn = [8, 16, 32].min { abs(log2($0 / hz / wish)) < abs(log2($1 / hz / wish)) } ?? Float(16)
        follow(&spinRate, 2 * .pi * hz / turn * (1 + 2.2 * gather) * roles.calm, dt, 2, 2)
        // Dreht der neue Song andersherum, läuft die Drehung aus und kehrt um
        heading += (moves.side - heading) * (1 - exp(-dt * 0.8))
        spin = (spin + spinRate * heading * pace * dt).truncatingRemainder(dividingBy: 200 * .pi)
        phase = (phase + spinRate * 0.75 * pace * dt).truncatingRemainder(dividingBy: 200 * .pi)

        // Nur kräftige Teile wachsen mit jeder Wiederkehr, sonst würde die dritte Strophe größer als der Refrain
        follow(&growth, 1 + ((d == nil ? 1 : section?.growth ?? 1) - 1) * Self.ease((energy - 0.55) / 0.3), dt, 1.1, 0.6)
        writhe(dt, hz, meter, options)
        flash *= exp(-dt * 2.6 * burstPace)
        stiff += ((gather > 0.4 ? 7 : 5) - stiff) * (1 - exp(-dt * 0.9 * burstPace))
        follow(&burstPace, 1, dt, 0.25, 0.25)
        shine = (0.10 * Self.wave(Float(body - body.rounded(.down))) * stroke.now * (0.35 + 0.65 * min(1, kick * 1.5)) * (1 - still) + 0.9 * gather * gather + 1.3 * flash + 0.7 * glimmer * Self.wave(pulse)) * amount * w
        coreSize = 1 - 0.45 * gather * amount * w + 0.8 * flash * amount * w
        for i in waves.indices { waves[i].age += dt }
        waves.removeAll { $0.age > $0.life }
        move(dt)
    }

    private mutating func begin(_ d: DanceFrame, _ o: Options) {
        for i in dancers.indices { dancers[i].off = .zero; dancers[i].vel = .zero; dancers[i].tail = dancers[i].home }
        waves = []; gather = 0; twist = 0; flash = 0; morph = 1; sceneAge = 0; lastDrop = 99; played = []; plain = 0; shown = []
        drive = d.character.drive(bpm: d.bpm)
        moves = d.moves; lastMoves = d.moves
        facing = moves.side; heading = moves.side; lobes = moves.lobes
        forget(); growth = 1
        hz = d.beat?.hz ?? 1.6; fade = 0; silence = 0; settled = false; join = 0
        formation = .orb; previous = .orb; winding = DanceWinding(); roles = DanceRoles()
        mix = d.mood ?? d.character.mood(bpm: d.bpm); mood = DanceMood(mix); accent = mood.color; bounce = mood.bounce; lift = mood.lift
        sceneStart = beats; sceneBeats = 8
        opening = beats; strokeBeat = .min; crisp = 0; crispEnd = -.infinity; sinceCrisp = 0; still = 0; hush = 0; waking = 0; hushed = false; settledDown = false; dip = 0; sigh = 0; sighing = 0; energy = d.energy
        land = SIMD3(-1, 1, -1) * moves.side
    }

    /// Fortlaufende Schläge: Nur der Bruchteil wird weich auf das Raster gezogen. Welche Zählzeit es ist, merkt sich `shiftToBar` –
    /// so dreht sich nichts schneller, nur weil die Takt-Eins neu erkannt wurde.
    private mutating func count(_ dt: Float, _ d: DanceFrame?) {
        guard let beat = d?.beat else { beats += Double(dt * hz); return }   // im alten Tempo weiter, bis das neue bekannt ist
        let goal = beat.position * Double(beat.hz)
        let off = goal - beats, part = off - off.rounded()
        hz += (beat.hz - hz) * (1 - exp(-dt * 2))
        beats += Double(dt * hz) * max(0.7, min(1.4, 1 + part * 2.2))
        let m = max(2, d?.meter ?? 4)
        shiftToBar = ((Int((goal - beats).rounded()) % m) + m) % m
    }

    // MARK: - Körper im Takt

    /// Langsames Driften um null (±1) in Wellen von zwei bis sechzehn Takten, bei jedem Song anders, beim selben immer gleich.
    private func drift(_ salt: UInt64, _ meter: Double) -> Float {
        let bars = max(0, beats - opening) / meter
        var sum: Float = 0
        for k in 1...4 {
            let x = bars / Double(1 << k), n = x.rounded(.down)
            func value(_ i: Double) -> Float {
                var z = (moves.mix &+ UInt64(i) &* 97 &+ UInt64(k) &* 13 &+ salt) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return Float((z ^ (z >> 31)) >> 40) / Float(1 << 23) - 1
            }
            sum += value(n) + (value(n + 1) - value(n)) * Self.ease(Float(x - n))
        }
        return sum / 2.2
    }

    /// Puls um einen Schlag: schwingt schnell hin, ist genau auf dem Schlag am weitesten und lässt langsamer nach.
    private static func beat(_ x: Float) -> Float { 0.5 + 0.5 * cos(.pi * max(-1, min(1, x < 0 ? x / 0.42 : x / 0.58))) }

    /// Seitliche Landung (x) und Höhe (y) zum Zeitpunkt `u` zwischen zwei Landungen: ankommen, etwas nachgeben, ruhen, weiter.
    private func step(at u: Float) -> SIMD2<Float> {
        let (a, b, x) = u < 1 ? (land.x, land.y, u) : (land.y, land.z, u - 1)
        let rest = a * (1 - 0.2 * Self.ease(x / 0.4)), go = Self.ease((x - 0.4) / 0.6)
        return SIMD2(rest + (b - rest) * go, 2.4 * go * (1 - go) - 0.3 * (Self.ease(x / 0.2) * (1 - Self.ease(x / 0.6))))
    }

    /// Wie ein Tänzer: Gewicht von einem Fuß auf den anderen, vor großen Akzenten eine kleine Gegenbewegung, im Break Ruhe.
    private mutating func tread(_ dt: Float, _ d: DanceFrame?, _ meter: Double, _ o: Options) {
        let bpm = hz * 60, sure = Self.ease(((d?.oneSure ?? 0) - 0.75) / 0.15)   // darunter liegt die Eins zu oft daneben
        half = bpm > (half ? 138 : 146)   // schnelle Songs tanzt er im halben Tempo
        body = beats + Double(hz * 0.010 * drift(1, meter))

        // Kraft je Schlag: die Eins am stärksten, vor allem am Anfang einer Phrase
        func accent(_ beat: Int) -> Float {
            let bar = Int(meter), at = beat + shiftToBar, k = ((at % bar) + bar) % bar
            var a = 1 + 0.15 * drift(2, meter)
            if k % 2 == 1, bar % 2 == 0 { a *= half ? 0.25 : 1 - 0.35 * max(0.4, sure) }   // auf der Zwei und Vier nur ein kleiner Puls
            guard k == 0 else { return a * (1 - 0.15 * sure) }
            let phrase = (Double(at) - sceneStart).truncatingRemainder(dividingBy: meter * 4) == 0
            return a * (1 + (phrase ? 0.75 : 0.5) * sure)
        }
        let beat = Int((body + 0.42).rounded(.down))
        if beat != strokeBeat { stroke = (beat == strokeBeat + 1 ? stroke.next : accent(beat), accent(beat + 1)); strokeBeat = beat }

        // Fließend bleibt das Tempo gleich. Abgesetzt fließt alles zwischen den Schlägen schneller und auf dem Schlag langsam; im Mittel bleibt das Tempo gleich
        let taste: Float = o.style == .flowing ? 0.7 : o.style == .groove ? 1.2 : 1
        let kicks = min(1, kick * 1.5), hold = min(1.35, (0.75 + 0.45 * kicks + 0.2 * winding.push) * taste)
        pace = max(0.6, 1 + crisp * hold * (0.375 - min(1, 0.4 + stroke.now) * Self.wave(Float(body - body.rounded())))) * (1 - 0.88 * still)

        // Landung auf der Eins und der Drei, bei schnellen Songs nur auf der Eins; gleitet in ein neues Tempo
        let apart = Int(meter) % 2 == 1 ? meter : half ? 4 : 2
        let aim = Float(((body + Double(shiftToBar)) / apart).truncatingRemainder(dividingBy: 1))
        var late = aim - swing; late -= late.rounded()
        swing += dt * hz / Float(apart) * max(0.5, min(1.5, 1 + late * 4))
        if swing >= 1 {
            swing -= 1
            let at = Int((body + 2 * apart).rounded())
            land = SIMD3(land.y, land.z, (land.z > 0 ? -1 : 1) * accent(at) * (1 + 0.2 * drift(3, meter)))
        }

        // Ausholen vor einer neuen Phrase: Er duckt sich im letzten Schlag und lehnt sich zur anderen Seite
        let phrase = meter * 4, ahead = Float(phrase - (beats + Double(shiftToBar) - sceneStart).truncatingRemainder(dividingBy: phrase))
        let crouch = ahead < 1.8 ? sin(.pi * pow(1 - ahead / 1.8, 1.4)) : 0
        follow(&dip, d?.beat == nil ? 0 : crouch * crouch * (0.35 + 0.65 * sure) * (1 - still) * (0.3 + 0.7 * crisp), dt, 18, 18)

        let w: Float = 2.4   // eine Schwingung in gut zweieinhalb Sekunden
        sighing += (-w * w * sigh - 0.5 * w * sighing) * dt; sigh += sighing * dt
        breathing = (breathing + 1.15 * dt).truncatingRemainder(dividingBy: 2 * .pi)

        // Strophe kleiner, Refrain größer und kräftiger
        let power = (0.62 + 0.63 * energy) * (0.35 + 0.65 * kicks) * (1 - 0.97 * still)
        swell = power * (0.05 + 0.06 * drive) * (o.style == .groove ? 1.45 : 1) * bounce * roles.calm * roles.calm
        sway = power * (0.062 + 0.028 * drive) * (o.style == .groove ? 1.35 : o.style == .flowing ? 0.85 : 1) * (1 - 0.8 * gather) * (0.55 + 0.45 * roles.order)
        follow(&aside, land.y > 0 ? 1 : -1, dt, 9, 9)
        let counter = SIMD2(-0.5 * dip * aside * sway, -0.045 * dip + 0.6 * sigh) + SIMD2(roles.carry.x, roles.carry.y + lift) * (1 - 0.8 * gather)
        // Fließend: ein durchgehender Bogen über acht bis zweiunddreißig Schläge, der nirgends anhält; gleitet in ein neues Tempo
        let wish = (3.4 + 7 * (1 - drive)) * (1 + 0.25 * resting)
        let arc = [8, 16, 32].min { abs(log2($0 / hz / wish)) < abs(log2($1 / hz / wish)) } ?? Float(16)
        var behind = Float((beats / Double(arc)).truncatingRemainder(dividingBy: 1)) - rock; behind -= behind.rounded()
        rock = (rock + dt * hz / arc * max(0.5, min(1.5, 1 + behind * 4)) * (1 - 0.88 * still)).truncatingRemainder(dividingBy: 1)
        // Ohne Schlagzeug fehlt der Puls: Dafür wiegt er weiter ausladend
        let sweep = 1 + 0.9 * lull * (1 - ember)
        func glide(_ x: Float) -> SIMD2<Float> { SIMD2(1.5 * sin(x * 2 * .pi) * facing, 0.6 * sin(x * 4 * .pi)) * sweep }
        // Der Lichtpuls trifft die Schläge; gleitet wie das Wiegen in ein neues Tempo
        let gap: Float = hz > 1.75 ? 4 : 2
        var off = Float(((beats + Double(shiftToBar)) / Double(gap)).truncatingRemainder(dividingBy: 1)) - pulse; off -= off.rounded()
        pulse = (pulse + dt * hz / gap * max(0.5, min(1.5, 1 + off * 4))).truncatingRemainder(dividingBy: 1)
        let early = 0.2 / arc   // die Mitte geht einen Fünftelschlag voran
        shift = (step(at: swing + 0.13) * SIMD2(1, 0.55) * crisp + glide(rock + early) * (1 - crisp)) * sway + counter
        trailing = (step(at: swing) * SIMD2(1, 0.55) * crisp + glide(rock) * (1 - crisp)) * sway + counter
        let roll = -0.8 * trailing.x
        lean = (cos(roll), sin(roll))
        size = (0.80 + 0.17 * energy + 0.05 * bass + 0.06 * voice + 0.10 * resting * (1 - hush) - 0.05 * hush) * (1 - 0.05 * dip + sigh) + (0.025 + 0.02 * hush) * still * sin(breathing) + 0.05 * glimmer * Self.wave(pulse)
    }

    /// Wie stark er gerade glimmt; lautere Klänge glimmen heller.
    private var glimmer: Float { lull * ember * (0.65 + 0.35 * min(1, loud * 1.5)) * (1 - gather) }

    // MARK: - Regie

    /// Wann welche Gestalt kommt und wann gesammelt und losgelassen wird.
    private mutating func direct(_ dt: Float, _ d: DanceFrame?, _ meter: Double, _ o: Options) {
        sceneAge += dt; morph = min(1, morph + dt / morphTime)
        let hz = Double(self.hz)
        let now = beats + Double(shiftToBar), bar = (now / meter).rounded(.down) * meter

        // Stille am Ende eines Songs: innehalten, ausatmen, als lockere Kugel schweben. Mit dem ersten Ton holt er Luft und öffnet sich
        let quiet = d?.hush ?? 99
        if quiet > 0.25, !hushed { hushed = true; sighing -= 0.12 }
        if quiet > 1, !settledDown { settledDown = true; settle() }
        if quiet > 0.25 { gather += -gather * (1 - exp(-dt * 3)); twist += (gather * 2.4 * facing - twist) * (1 - exp(-dt * 6)); return }
        if hushed {
            hushed = false
            if settledDown { settledDown = false; sighing += 0.45; next(d, o, bar, meter, hz, time: 2.4) }
        }

        // Beim Ausblenden fängt er nichts Neues mehr an
        if (d?.ebb ?? 0) > 0.3 { sceneBeats = max(sceneBeats, now - sceneStart + meter); return }

        // Neuer Song: mit einer eigenen Bewegung anfangen
        if let l = lastMoves, l != moves { lastMoves = moves; opening = beats; played = []; plain = 0; shown = []; forget(); next(d, o, bar, meter, hz, time: 2.8); stiff = min(stiff, 1.8) }

        if let s = d?.section, s != section { arrive(s, d?.at ?? s.since, now, bar, meter, hz) }

        // Echter Drop: sofort, egal was gerade läuft
        let age = d?.dropAge ?? 99
        if age < 0.4, age < lastDrop - 0.4 {
            let s = d?.dropSize ?? 1
            // Kennt er den Teil, der jetzt kommt, schon, explodiert er etwas größer als beim letzten Mal
            let again = section.flatMap { followed[$0.id] }.flatMap { homes[$0] } != nil
            next(d, o, bar, meter, hz, time: 0.55 / burstTempo, peak: true)
            if o.specials { explode((0.75 + 0.45 * s) * (o.style == .flowing ? 0.6 : 1) * max(0.6, mood.burst) * (again ? 1.15 : 1)) } else { flash = 0.5 }
            gather *= 0.4
        }
        lastDrop = age

        let left = sceneStart + sceneBeats - now
        // Sonst explodiert er nur, wo die Musik es tut. Allein im Spektakel setzt er in vollen Teilen auch eigene Höhepunkte
        let showy = o.style == .spectacle && o.specials && energy > 0.7 && d?.beat != nil && (d?.oneSure ?? 0) > 0.8
        var goal: Float = 0
        if d?.resting == true {
            // Break: weit und still schweben, mit der Spannung immer dichter zusammenziehen
            goal = max(min(0.22, restTime * 0.02), 0.95 * (d?.tension ?? 0))
        } else if showy {
            // Vor dem Wechsel sammelt er sich, genau auf der Eins lässt er los
            let x = Float(1 - left / 4)
            if x > 0 { goal = x * x * (3 - 2 * min(1, x)) * (0.5 + 0.35 * drive) }
        }
        if !o.specials { goal *= 0.5 }
        // Die erste Bewegung, die er in einem Abschnitt eine Weile tanzt, gehört zu ihm
        if let s = section, homes[s.id] == nil, !turning, !played.isEmpty, !formation.isFigure, sceneAge > 3 {
            homes[s.id] = formation
        }
        gather += (max(0, min(1, goal)) - gather) * (1 - exp(-dt * (goal > gather ? 7 : 9)))
        twist += (gather * 2.4 * facing - twist) * (1 - exp(-dt * 6))

        // Im Break bleibt er bei dem, was er gerade ist – außer es dauert sehr lang
        if d?.resting == true, still > 0.3, restTime < 30 { sceneBeats = max(sceneBeats, now - sceneStart + meter); return }
        guard left <= 0 || left > sceneBeats + meter * 2, sceneAge > 3 else { return }
        if d?.resting == true, gather > 0.3 { sceneBeats += meter; return }   // im Aufbau nicht mehr wechseln
        let burst = showy && gather > 0.2
        next(d, o, bar, meter, hz, time: burst ? 0.8 / burstTempo : Float(min(3, max(1.4, meter / hz))))
        if burst { explode((0.28 + 0.4 * drive) * (0.6 + 0.6 * loud) * mood.burst) }
    }

    /// Lässt die laufende Bewegung los und wird wieder zur lockeren Kugel.
    private mutating func settle() {
        if morph < 1 { join = 2 }
        stiff = min(stiff, 1.6)   // ohne Eile
        previous = formation; formation = .orb; morph = 0; morphTime = 5; sceneAge = 0; recalled = nil; turning = false
    }

    /// Ein Abschnitt ist erkannt: Kennt er ihn schon, holt er zum nächsten Takt dessen Bewegung zurück, sonst sucht er eine neue.
    private mutating func arrive(_ s: DanceSection, _ at: Double, _ now: Double, _ bar: Double, _ meter: Double, _ hz: Double) {
        let last = section
        section = s
        if s.occurrence == 1 { homes[s.id] = nil }   // nach einem Gerätewechsel zählt das Ohr neu
        guard let last, last.id != s.id else { return }
        followed[last.id] = s.id
        recalled = nil
        let since = (at - s.since) * hz   // so viele Schläge läuft er schon
        guard since < meter * 5 else { return }
        if s.occurrence > 1, let home = homes[s.id] {
            guard formation != home else { return }
            recalled = home
        } else if Double(sceneAge) * hz < since + 2 { return }   // hat zur Grenze ohnehin gerade gewechselt
        var to = bar + meter
        while to - now < 1 || Double(sceneAge) + (to - now) / hz < 3.1 { to += meter }
        to = min(to, sceneStart + sceneBeats)
        sceneBeats = to - sceneStart; turning = true
    }

    private mutating func forget() { section = nil; homes = [:]; followed = [:]; recalled = nil; turning = false }

    private mutating func next(_ d: DanceFrame?, _ o: Options, _ bar: Double, _ meter: Double, _ hz: Double, time: Float, peak: Bool = false) {
        let level = max(0, min(1, drive * 0.75 + 0.35 * (loud - 0.5) + (peak ? 0.3 : 0) - 0.4 * resting))
        // Figuren sind seltene Höhepunkte: erst nach etlichen Wechseln und nur, wenn der Song gerade trägt
        let wait = o.style == .spectacle ? 6 : o.style == .flowing ? 4 : 5
        // Beim Drop schon das zeigen, was beim letzten Mal an dieser Stelle kam
        let home = recalled ?? (peak ? section.flatMap { followed[$0.id] }.flatMap { homes[$0] } : nil)
        let figure = plain >= wait && !peak && home == nil && resting < 0.3 && loud > 0.3
        plain = figure ? 0 : plain + 1
        let set = moves.formations(drive: drive, mood: mood, figures: figure, winding: winding)
        // Aus dem Vorrat dieses Songs: passend zur Stelle, möglichst lange nicht gezeigt
        func cost(_ f: DanceFormation) -> Float {
            let ago = played.lastIndex(of: f).map { played.count - $0 } ?? 9
            let taken: Float = homes.contains { $0.key != section?.id && $0.value == f } ? 0.5 : 0   // gehört zu einem anderen Abschnitt
            return taken + abs(f.energy - level) * (peak ? 1.6 : 0.8) - 0.45 * mood.likes(f) + 0.4 * moves.taste(f) + (f == formation ? 9 : 0) - (f.isWinding && !formation.isWinding ? 0.35 : 0) - (f.isWinding ? 0.6 * (winding.suits(f) - 0.4) : 0) + max(0, 1.1 - 0.22 * Float(ago))
                + (shown.lastIndex(of: f).map { 3 / Float(shown.count - $0) } ?? 0)
        }
        if morph < 1 { join = 2; stiff = min(stiff, 2.5) }   // mitten im Übergang: von dort weiter, wo er gerade ist
        previous = formation
        if previous != .galaxy, previous != .blossom { lobes = moves.lobes }
        formation = home ?? set.min { cost($0) < cost($1) } ?? .orb
        recalled = nil; turning = false
        if figure { shown.append(formation) }
        played.append(formation); if played.count > 12 { played.removeFirst(6) }
        morph = 0; morphTime = time; sceneAge = 0
        // Etwa 14 Sekunden je Bewegung, eine Figur nur halb so lang, immer vier, acht oder sechzehn Takte
        let wish = figure ? 7.0 : o.style == .flowing ? 18.0 : o.style == .spectacle ? 9.5 : 14
        let bars = [4.0, 8, 16].min { abs(log($0 * meter / hz / wish)) < abs(log($1 * meter / hz / wish)) } ?? 8
        sceneStart = bar; sceneBeats = bars * meter
        // Abgesetzt tanzt er selten: nur vier Takte in kräftigen Teilen mit klarem Schlag, danach fließt er wieder mehrere Bewegungen lang
        sinceCrisp += 1
        let punchy = kick * 1.5 > 0.55 && energy > 0.6 && drive > 0.45 && resting < 0.3 && (d?.oneSure ?? 0) > 0.8
        if punchy, !figure, !peak, o.style != .flowing, sinceCrisp >= (o.style == .groove ? 2 : 4) { sinceCrisp = 0; crispEnd = bar + 4 * meter }
        else { crispEnd = -.infinity }
    }

    /// Eine Explosion ist nach genau einem Schlag am weitesten. Treibt ein langsamer Song kräftig an (etwa Trap), zählt der halbe Schlag.
    private var burstTempo: Float {
        let felt = hz < 1.35 && drive > 0.55 ? hz * 2 : hz > 2.7 && drive < 0.5 ? hz / 2 : hz
        return max(0.5, min(1.45, felt / 2.18))
    }

    /// Alles fliegt auseinander und wird von der nächsten Bewegung weich eingefangen – so schnell, wie der Song schlägt.
    private mutating func explode(_ s: Float) {
        burstPace = burstTempo
        stiff = 1.5 * burstPace; flash = min(1, 0.35 + 0.6 * s); sighing += 0.32 * s
        waves.append((0, s, 1.8 / burstPace)); if waves.count > 3 { waves.removeFirst() }
        for i in dancers.indices {
            let p = dancers[i], l = simd_length(p.pos)
            let out = simd_normalize((l > 0.02 ? p.pos / l : p.home) + p.home * 0.6)
            let round = simd_cross(SIMD3<Float>(0, 0.35, 1), out) * facing
            // Wenige fliegen sehr weit, die meisten bilden eine Schale
            let far = 0.55 + 0.6 * p.a + 0.7 * p.c * p.c * p.c
            dancers[i].vel += (out * far + round * 0.35) * (4.8 * s * burstPace)
        }
    }

    // MARK: - Bewegung

    private mutating func move(_ dt: Float) {
        let n = max(1, Int((dt * 90).rounded(.up))), h = dt / Float(n)
        let beat = Float(body - Double(strokeBeat)), slow = Float((beats / 16).truncatingRemainder(dividingBy: 1))
        let pull = 1 - 0.80 * gather
        let ct = cos(twist), st = sin(twist), depth = roles.carry.z * pull, roles = self.roles, form = self.form
        let from = previous, to = formation, m = morph
        let join = self.join, cut = crisp, once = 1 / max(dt, 0.001)
        self.join = max(0, join - 1)
        let trail = 1 - exp(-dt * 13)
        let glimmer = self.glimmer, pulse = self.pulse
        let glow = 0.92 - 0.18 * resting + 0.75 * gather + 0.8 * flash
        // Kurz herausnehmen, damit `place` den Rest lesen darf und nichts kopiert wird
        var row = dancers
        dancers = []
        row.withUnsafeMutableBufferPointer { all in
            for i in all.indices {
                var p = all[i]
                let e = Self.ease(m * 1.45 - p.b * 0.45)
                var (t, light) = place(to, i, p)
                if e < 0.999 {
                    let (o, l) = place(from, i, p)
                    // Unterwegs ein Bogen statt einer Geraden
                    t = o + (t - o) * e; light = l + (light - l) * e
                    let g = 0.9 * e * (1 - e) * facing, cg = cos(g), sg = sin(g)
                    t = SIMD3(t.x * cg - t.y * sg, t.x * sg + t.y * cg, t.z)
                }
                let (moved, leads) = roles.move(form.bend(t), own: p.b)
                t = moved; light *= 1 + 0.22 * leads
                // Der Puls läuft von innen nach außen durch den Schwarm und kommt außen genau auf dem Schlag an
                let far = min(1.6, simd_length(t)), late = min(1, far / 1.15)
                let x = beat + 0.09 * (1 - late)
                let hit = x < 0.58 ? stroke.now * Self.beat(x) : stroke.next * Self.beat(x - 1)
                let w = hit * cut + Self.wave(beat - far * 0.16) * (1 - cut)
                t *= (1 + swell * w * (0.5 + 0.5 * far)) * size * (1 + (growth - 1) * max(0, min(1, (1.7 - far) / 0.6)))   // wächst mit jeder Wiederkehr, weit außen kaum noch
                // Ein Lichtband wandert in vier Takten einmal durch die Reihe
                let band = Self.wave(p.u - slow); light *= 0.82 + 0.3 * band * band + 0.35 * swell * 6 * w
                // Glimmen: Das Licht schwillt von innen nach außen durch den Schwarm, einzelne Punkte etwas früher oder später
                if glimmer > 0.01 { light *= 1 + glimmer * (1.5 * Self.wave(pulse - far * 0.14 - (p.b - 0.5) * 0.10) - 0.5) }
                if gather > 0.001 {
                    // Spiralig nach innen, die äußeren zuerst
                    let k = pull + (1 - pull) * 0.25 * p.c
                    t = SIMD3((t.x * ct - t.y * st) * k, (t.x * st + t.y * ct) * k, t.z * k)
                }
                let move = shift + (trailing - shift) * late
                t = SIMD3(t.x * lean.c - t.y * lean.s + move.x, t.x * lean.s + t.y * lean.c + move.y, t.z + depth)
                // Er bleibt im Bild: Was weit hinausragt, wird weich eingeholt
                let out = simd_length(t)
                if out > 1.1 { t *= (1.1 + 0.36 * (1 - exp((1.1 - out) / 0.36))) / out }
                if spark > 0.02, p.c > 0.86 { light += spark * 0.9 * (p.c - 0.86) / 0.14 }

                // Springt der Platz, bleibt der Punkt samt Schwung, wo er ist, und die Feder führt ihn weich hinüber
                let flow = (t - p.goal) * once
                if join == 2 { p.off += p.goal - t; p.vel += p.flow } else { if join == 1 { p.vel -= flow }; p.flow = flow }
                p.goal = t
                let om = stiff * (0.8 + 0.4 * p.b)
                for _ in 0..<n { p.vel += (p.off * (-om * om) - p.vel * (1.7 * om)) * h; p.off += p.vel * h }
                p.pos = t + p.off
                p.tail += (p.pos - p.tail) * trail
                p.light = light * glow
                all[i] = p
            }
        }
        dancers = row
    }

    /// Haltung des ganzen Körpers: Eine Achse wandert langsam durch den Raum, um sie windet er sich im Takt.
    /// Welche Art überwiegt, entscheidet der Klang; alle vier Takte mischt sie sich etwas neu, damit nichts stehen bleibt.
    private mutating func writhe(_ dt: Float, _ hz: Float, _ meter: Double, _ o: Options) {
        // Eine Windung dauert 4, 8 oder 16 Schläge: ruhige Songs winden sich träge, wilde schnell
        let wish = 2.4 + 4.2 * (1 - drive) + 0.4 * resting
        let turn = [4, 8, 16].min { abs(log2($0 / hz / wish)) < abs(log2($1 / hz / wish)) } ?? Float(8)
        follow(&windRate, 2 * .pi * hz / turn, dt, 1.2, 1.2)
        // Harte Songs schieben sich im Schlag leicht voran, weiche fließen gleichmäßig; im Mittel bleibt das Tempo gleich
        let shove = 1 + (1 - crisp) * winding.push * 0.8 * (Self.wave(Float(beats - beats.rounded(.down))) - 0.375)
        form.wind = (form.wind + windRate * pace * shove * dt).truncatingRemainder(dividingBy: 200 * .pi)
        wander = (wander + (0.16 + 0.22 * drive) * pace * dt).truncatingRemainder(dividingBy: 200 * .pi)

        let part = Int(((beats + Double(shiftToBar)) / (meter * 4)).rounded(.down))
        var fit = winding.fits
        for i in 0..<DanceWinding.kinds {
            let z = (moves.mix &+ UInt64(truncatingIfNeeded: part &* 31 &+ i)) &* 0x9E37_79B9_7F4A_7C15
            fit[i] += 0.28 * Float((z ^ (z >> 29)) >> 44) / Float(1 << 20)
        }
        let best = fit.max()
        for i in 0..<DanceWinding.kinds { form.gait[i] += (0.08 + 0.92 * exp(-6 * (best - fit[i])) - form.gait[i]) * (1 - exp(-dt * 0.9)) }
        // In einer Figur und beim Zusammenziehen hält er stiller
        let goal: Float = (formation.isFigure ? 0.3 : 1) * winding.power * (0.82 + 0.3 * energy) * growth * roles.calm * (1 - 0.7 * gather) * (1 - 0.6 * hush)
        follow(&form.amount, goal, dt, 1.4, 2.5)
        form.fine = winding.fine; form.ripple = winding.ripple

        form.point(wander * facing, up: 0.75 * sin(wander * 0.73))
    }

    /// Platz eines Tänzers in einer Gestalt (Bildschirm: x rechts, y oben, z zum Betrachter) und seine Helligkeit.
    private func place(_ f: DanceFormation, _ i: Int, _ p: Dancer) -> (SIMD3<Float>, Float) {
        // Auch hinter einer Figur bleibt ein Teil des Schwarms als kleine Kugel stehen
        let stay = p.a * 7.31 + p.b * 3.17
        if f.isFigure, f != .heart, stay - stay.rounded(.down) < 0.32 {
            let (v, light) = shape(.orb, i, p)
            return (v * 0.62, light * 0.85)
        }
        // Um die Stränge herum hält ein lockerer Teil die Kugel
        if f.isWinding, f != .swirl, stay - stay.rounded(.down) < 0.20 {
            let (v, light) = shape(.orb, i, p)
            return (v * 0.94, light * 0.5)
        }
        return shape(f, i, p)
    }

    private func shape(_ f: DanceFormation, _ i: Int, _ p: Dancer) -> (SIMD3<Float>, Float) {
        let tau = 2 * Float.pi, side = facing
        // Wie weit und wie fein er sich zu dieser Musik windet; feine Musik macht auch die Stränge schlanker
        let far = winding.power, fine = winding.fine, slim: Float = 1.28 - 0.28 * fine
        // Zwei Gruppen, die auch verschiedene Farben tragen
        let pair: Float = i % 2 == 0 ? 1 : -1
        func tilt(_ v: SIMD3<Float>, _ a: Float) -> SIMD3<Float> { let c = cos(a), s = sin(a); return SIMD3(v.x, v.y * c - v.z * s, v.y * s + v.z * c) }
        func roll(_ v: SIMD3<Float>, _ a: Float) -> SIMD3<Float> { let c = cos(a), s = sin(a); return SIMD3(v.x * c - v.y * s, v.x * s + v.y * c, v.z) }
        func turn(_ v: SIMD3<Float>, _ a: Float) -> SIMD3<Float> { let c = cos(a), s = sin(a); return SIMD3(v.x * c + v.z * s, v.y, v.z * c - v.x * s) }
        // Gefüllte Kugel: außen dichter, innen locker
        let ball = p.home * (0.42 + 0.66 * p.a.squareRoot())
        // Weitere feste Zufallswerte und ein Platz im Querschnitt eines Strangs, zur Mitte hin dichter
        func chance(_ x: Float) -> Float { x - x.rounded(.down) }
        func puff(_ r: Float) -> SIMD3<Float> {
            let z: Float = 2 * chance(p.b * 61.7) - 1, q: Float = tau * chance(p.c * 47.3), w: Float = (1 - z * z).squareRoot()
            return SIMD3<Float>(cos(q) * w, sin(q) * w, z) * (r * chance(p.a * 83.1).squareRoot())
        }
        switch f {
        case .orb:
            // Kugel aus zwei gegenläufig gleitenden Schalen
            let r: Float = pair > 0 ? 1.10 : 0.74
            let v = turn(p.home, spin * (pair > 0 ? 1 : -1.3)) * (r * (0.86 + 0.2 * p.a))
            return (tilt(v * (1 + 0.05 * sin(p.home.y * 4 + phase * 2)), 0.35 * sin(phase * 0.31)), 0.9)
        case .flock:
            // Starenschwarm: Die gefüllte Kugel dehnt und biegt sich als Ganzes, zwei Teilschwärme fließen ineinander
            let long: Float = 1.12 + 0.08 * sin(phase * 0.6), q: Float = phase * 0.4 + pair * 0.45
            var v = turn(ball, spin * 0.5)
            v = SIMD3<Float>(v.x * long, v.y * 0.86, v.z)
            let dx: Float = sin(v.y * 1.9 + q * 2), dy: Float = sin(v.x * 1.7 - q * 3), dz: Float = cos(v.x * 1.5 + q * 2)
            v += SIMD3<Float>(0.16 * dx, 0.22 * dy, 0.18 * dz)
            return (roll(v, phase * 0.3 * side), 0.85 + 0.25 * p.a)
        case .tide:
            // Wellen laufen langsam von Pol zu Pol über die Kugel
            let w: Float = sin(p.home.y * 3.4 - phase * 1.5), side2: Float = sin(p.home.x * 2.2 + phase)
            let r: Float = (pair > 0 ? 1.04 : 0.78) * (0.88 + 0.18 * p.a) + 0.13 * w + 0.07 * side2
            return (roll(turn(p.home, spin * 0.5) * r, 0.4 * sin(phase * 0.3)), 0.8 + 0.25 * w)
        case .bloom:
            // Atmet auf: Die äußeren schweben weit hinaus, die inneren halten die Kugel
            let open: Float = 0.5 - 0.5 * cos(phase * 0.8 - p.home.y * 0.6)
            let r: Float = 0.62 + 0.36 * p.a + 0.62 * open * p.c * p.c
            return (tilt(turn(p.home, spin * 0.6 + open * 0.5 * p.c), 0.3 * sin(phase * 0.4)) * r, 0.75 + 0.35 * (1 - p.c * open))
        case .orbit:
            // Dichte Kugel, um die ein lockerer Teil des Schwarms in breiter Bahn zieht
            if p.c < 0.6 { return (turn(ball, -spin * 0.8) * 0.8, 0.95) }
            let q: Float = tau * p.a + spin * 1.2 + p.home.x * 0.3, r: Float = 1.05 + 0.38 * p.b
            let high: Float = p.home.y * 0.34 + 0.16 * sin(q * 2 + phase)
            let v = SIMD3<Float>(cos(q) * r, high, sin(q) * r)
            return (roll(tilt(v, 0.45 + 0.2 * sin(phase * 0.4)), 0.4 * side * sin(phase * 0.3)), 0.9)
        case .streamers:
            // Aus der Kugel lösen sich Schweife, schwingen herum und tauchen wieder ein
            if p.c < 0.62 { return (turn(ball, spin) * 0.88, 0.9) }
            let arms = 3, arm = Float(Int(p.b * 2.999) % arms), k: Float = p.a
            let out: Float = 0.55 + 0.45 * sin(phase * 0.8 + arm * 2.1)
            let q: Float = tau * arm / Float(arms) + k * 1.9 * side - spin * 0.9
            let r: Float = 0.80 + 0.72 * k * out, loose: Float = 0.16 + 0.14 * k
            let v = SIMD3<Float>(cos(q) * r, sin(q) * r, 0.5 * sin(q * 2 + phase)) + p.home * loose
            return (tilt(v, -0.5 + 0.2 * sin(phase * 0.4)), 1.1 - 0.35 * k)
        case .split:
            // Die Kugel zieht sich in zwei Hälften, die sich umkreisen und wieder verschmelzen
            let apart: Float = 0.15 - 0.15 * cos(phase * 0.8), q: Float = spin * 0.8
            let v = turn(ball, spin * pair) * (1 - 0.45 * apart)
            let c = SIMD3<Float>(cos(q), 0.35 * sin(q), sin(q) * 0.7) * (apart * 1.1 * pair)
            return (v + c, 0.95)
        case .storm:
            // Wirbelnde Kugel: Die Schichten drehen verschieden schnell, am Äquator bauscht sie sich auf
            let layer: Float = 1 + 0.2 * Float(Int(p.a * 4.99)), flat: Float = 1 - p.home.y * p.home.y
            let r: Float = 1.18 - 0.13 * Float(Int(p.a * 4.99)) + (p.b - 0.5) * 0.12
            let gust: Float = 0.12 * flat * sin(atan2(p.home.z, p.home.x) * 3 + phase * 3)
            let v = turn(p.home, spin * layer * 1.5) * (r + 0.10 * flat + gust)
            return (roll(tilt(v, 0.45 + 0.25 * sin(phase * 0.6)), 0.5 * sin(phase * 0.5) * side), 1)
        case .coil:
            // Eingerollte Schlange: Der Körper liegt in Windungen auf der Kugel, zieht sie enger und wieder weiter, Wülste laufen hindurch
            let k: Float = p.u - 0.5, high: Float = .pi * (0.5 + 0.80 * k), turns: Float = 1.3 + 1.8 * fine + 0.8 * far * sin(phase * 0.6)
            let q: Float = tau * turns * k * side + spin * 0.8, push: Float = sin(k * 14 - phase * 2)
            let r: Float = 0.90 + 0.09 * far * push
            let v = SIMD3<Float>(sin(high) * cos(q), cos(high) * 1.02, sin(high) * sin(q)) * r + puff((0.19 + 0.06 * far * push) * slim)
            return (roll(tilt(v, 0.5 + 0.25 * sin(phase * 0.4)), 0.6 * side * sin(phase * 0.25)), 0.95 + 0.2 * push)
        case .knot:
            // Ein langer Körper kriecht als Knoten durch seine eigenen Schlingen, vorn dick, hinten dünn
            let q: Float = tau * p.u * 0.90 + spin * 0.7, fat: Float = 0.12 + 0.16 * sin(.pi * min(1, 0.12 + p.u * 0.95))
            let r: Float = 0.70 + (0.26 + 0.10 * far) * cos(3 * q) + 0.09 * winding.ripple * sin(q * 11 - phase * 2), z: Float = (0.40 + 0.13 * far) * sin(3 * q) + 0.12 * sin(q * 2 + phase)
            let v = SIMD3<Float>(cos(2 * q) * r, sin(2 * q) * r * side, z) + puff(fat * slim)
            return (roll(tilt(v, 0.55 * sin(phase * 0.5)), phase * 0.2 * side), 0.8 + 0.4 * p.u)
        case .evert:
            // Stülpt sich um: strömt durch die Mitte nach oben und außen herum zurück, in vier Strängen, die sich dabei eindrehen
            let q: Float = tau * p.b + spin * 1.1, k: Float = (0.45 + 0.55 * p.a).squareRoot() * 0.985
            let w: Float = 0.5 - 0.5 * k * cos(q), r: Float = w.squareRoot(), y: Float = k * sin(q) / (2 * r)
            let arm: Float = Float(Int(p.c * 3.999)), loose: Float = chance(p.c * 3.999) - 0.5
            let g: Float = tau * (arm + 0.28 * slim * loose) / 4 + (0.3 + 0.85 * far) * side * sin(q) + 0.16 * winding.ripple * sin(q * 5) + spin * 0.4
            let v = SIMD3<Float>(cos(g) * r, y, sin(g) * r) * 1.12
            return (roll(tilt(v, 0.65 + 0.3 * sin(phase * 0.4)), 0.45 * side * sin(phase * 0.3)), 0.8 + 0.35 * (1 - r))
        case .braid:
            // Drei Stränge flechten sich zu einer Kugel und gleiten dabei umeinander
            let y: Float = p.u * 2 - 1, wide: Float = (1.02 - 0.92 * y * y).squareRoot()
            let q: Float = y * (1.1 + 1.45 * fine) * side + spin + tau * Float(Int(p.a * 2.999)) / 3
            let v = SIMD3<Float>(sin(q) * (0.70 + 0.19 * far) * wide, y * 1.12, sin(q * 2) * (0.32 + 0.19 * far) * wide) + puff((0.07 + 0.10 * wide) * slim)
            return (roll(tilt(v, 0.3 * sin(phase * 0.5)), phase * 0.25 * side), 0.95 + 0.2 * cos(q * 2))
        case .swirl:
            // Zwei Hälften in zwei Farben rühren sich ineinander, mal enger, mal weiter: innen dreht er weiter als außen
            let half = SIMD3<Float>(abs(ball.x) * pair, ball.y, ball.z), r: Float = min(1, (half.x * half.x + half.y * half.y).squareRoot())
            let q: Float = (1.6 + 2.8 * fine + 3.2 * far * sin(phase * 0.5)) * (1 - r) * side + spin * 0.6
            let v = roll(half, q), lift: Float = 0.16 * pair * sin(phase * 0.8 + r * 3)
            return (tilt(SIMD3<Float>(v.x, v.y, v.z * 0.85 + lift), 0.45 * sin(phase * 0.35)), 0.85 + 0.25 * r)
        case .tangle:
            // Knäuel: Sieben Aale ziehen kreuz und quer über die Kugel, tauchen untereinander durch und schlängeln sich dabei
            let n: Float = Float(Int(p.a * 6.999)), way: Float = Int(n) % 2 == 0 ? 1 : -1, k: Float = p.b * 2 - 1
            let up: Float = 1 - 2 * (n + 0.5) / 7, flat: Float = (1 - up * up).squareRoot(), g: Float = n * 2.4
            let pole = SIMD3<Float>(cos(g) * flat, up, sin(g) * flat)
            let one = simd_normalize(simd_cross(pole, SIMD3<Float>(0.31, 0.52, 0.80))), two = simd_cross(pole, one)
            let q: Float = k * 1.5 + spin * way + n, dive: Float = 0.80 + (0.10 + 0.15 * far) * sin(q * 2 + phase * 0.8 + n * 1.7)
            let v = (one * cos(q) + two * sin(q)) * dive + pole * ((0.08 + 0.17 * far) * sin(k * (2 + 3 * fine) - phase * 3 * way + n)) + puff((0.17 - 0.08 * k * k) * slim)
            return (turn(v, spin * 0.3), 1.1 - 0.3 * k * k)
        case .galaxy:
            let core = p.c < 0.2
            let root = p.a.squareRoot(), r: Float = core ? 0.3 * root : 0.18 + 1.2 * root
            let more: Float = lobes > 4 && i % 4 > 1 ? 0.25 : 0
            let arm: Float = (pair > 0 ? 0 : 0.5) + more
            let blur: Float = core ? tau : 1.15 / (0.45 + r)
            let q: Float = tau * arm + 2.5 * r * side + (p.b - 0.5) * blur - spin
            let thick: Float = (p.c - 0.5) * 0.34 * max(0.15, 1.2 - r)
            let v = SIMD3<Float>(cos(q) * r, sin(q) * r, thick)
            return (roll(tilt(v, -1.02 + 0.22 * sin(phase * 0.4)), 0.35 * side), core ? 1.15 : 1.1 - 0.35 * r)
        case .helix:
            let y = (p.u * 2 - 1) * 1.28, rung = p.c > 0.84
            let q: Float = y * 2.5 * side + spin * 1.3 + (pair > 0 ? 0 : Float.pi)
            let wide: Float = 0.6 + 0.10 * sin(y * 2 - phase), r: Float = rung ? wide * (p.a * 2 - 1) : wide
            let hx: Float = cos(q) * r + (p.a - 0.5) * 0.10, hz: Float = sin(q) * r + (p.b - 0.5) * 0.10
            let v = SIMD3<Float>(hx, y, hz)
            return (roll(v, (0.42 + 0.14 * sin(phase * 0.5)) * side), rung ? 0.6 : 1)
        case .ring:
            // Zwei verschränkte Ringe, in denen die Punkte strömen
            let q = tau * p.a + spin * 1.2 * pair, k = tau * p.b + q * 2, t: Float = 0.05 + 0.09 * p.c
            let r: Float = (pair > 0 ? 1.22 : 0.86) + t * cos(k)
            let v = SIMD3(cos(q) * r, sin(q) * r, t * sin(k))
            return (roll(tilt(v, pair * (1.05 + 0.3 * sin(phase * 0.5))), phase * 0.35 * side), 1)
        case .aurora:
            // Zwei wehende Bänder aus Licht
            let x = (p.u * 2 - 1) * 1.6
            let w1: Float = 0.30 * sin(x * 1.7 + phase * 1.4 + pair), w2: Float = 0.13 * sin(x * 3.1 - phase + 2 * pair)
            let mid: Float = 0.34 * pair + w1 + w2, broad: Float = 0.42 + 0.18 * sin(x * 2.2 - phase)
            let v = SIMD3<Float>(x, mid + (p.a - 0.5) * broad, 0.42 * cos(x * 1.5 - phase * 1.1 + pair * 0.8))
            return (roll(v, 0.16 * side), 0.55 + 0.75 * p.a)
        case .couple:
            // Zwei Schwärme umkreisen sich und kommen sich immer wieder nah
            let near = 0.66 + 0.22 * cos(phase * 0.8), q = spin * 1.1 + (pair > 0 ? 0 : .pi)
            let c = SIMD3(cos(q) * near, 0.16 * sin(q * 2), sin(q) * near)
            if p.c > 0.86 {
                // Ein Band dazwischen hält sie zusammen
                let k = p.a * 2 - 1
                return (tilt(SIMD3(c.x * k, c.y * k + 0.14 * sin(k * 5 + phase * 2), c.z * k), 0.5), 0.7)
            }
            let fat: Float = 0.50 * (0.8 + 0.25 * p.a), hum: Float = 1 + 0.12 * sin(p.home.y * 4 + phase * 2)
            let ball = turn(p.home, -spin * 1.6 * pair) * (fat * hum)
            return (tilt(c, 0.5) + ball, 1)
        case .blossom:
            // Blüte, die sich langsam öffnet und schließt
            let q = p.a * tau, open = 0.5 + 0.5 * sin(phase * 0.7), k = lobes
            let inner = pair < 0
            let off: Float = inner ? .pi / 2 : 0, leaf: Float = abs(cos(k * 0.5 * q + off)), base: Float = inner ? 0.72 : 1
            let edge: Float = base * (0.55 + 0.45 * leaf)
            let r: Float = p.b.squareRoot() * edge * (1.0 + 0.45 * open)
            let cup: Float = r * r * (0.75 - open) * (inner ? 1.4 : 0.8), front: Float = inner ? 0.18 : 0
            let v = SIMD3<Float>(cos(q) * r, sin(q) * r, cup + front)
            return (tilt(roll(v, spin * 0.35), -0.55 + 0.15 * sin(phase * 0.5)), 0.65 + 0.5 * p.b)
        case .vortex:
            let h = p.u, y = (h * 2 - 1) * 1.12, r: Float = 0.11 + 0.80 * pow(h, 1.5) * (0.85 + 0.25 * p.a)
            let q = tau * p.b + spin * (2.6 - 1.4 * h)
            let bend = 0.24 * sin(y * 1.5 + phase * 1.4) * (1.1 - h)
            return (tilt(SIMD3(cos(q) * r + bend, y, sin(q) * r + bend * 0.5), 0.34), 0.75 + 0.4 * (1 - h))
        case .heart:
            let q = p.a * tau, r = pow(p.b, 0.3), s = sin(q)
            let x = 0.94 * s * s * s
            let y1: Float = 13 * cos(q) - 5 * cos(2 * q), y2: Float = 2 * cos(3 * q) + cos(4 * q), y: Float = (y1 - y2) / 17 + 0.12
            let deep: Float = (p.c - 0.5) * 0.7 * (1.1 - r), breath: Float = 1.12 + 0.05 * sin(phase)
            let v = SIMD3<Float>(x * r, y * r, deep) * breath
            return (turn(v, 0.45 * sin(phase * 0.6)), 0.7 + 0.4 * r)
        case .infinity:
            // Zwei Ströme auf einer liegenden Acht
            let q: Float = tau * p.a + spin * 0.9 + (pair > 0 ? 0 : 0.3)
            let k: Float = 1.3 / (1 + sin(q) * sin(q)), w: Float = 0.07 + 0.09 * p.c, z: Float = tau * p.b + q
            let vx: Float = cos(q) * k + w * cos(z), vy: Float = sin(q) * cos(q) * k * 1.15 + w * sin(z), vz: Float = 0.45 * sin(q) + pair * 0.07
            let v = SIMD3<Float>(vx, vy, vz)
            return (roll(tilt(v, 0.25 * sin(phase * 0.45)), 0.22 * sin(phase * 0.5) * side), 1)
        }
    }

    // MARK: - Ausgabe

    /// Punkt `i` der Kugel in Tanzhaltung. `rest`: sein Platz ohne Tanz; `x`, `y`, `z`: Bildschirmrichtungen in Schwarm-Koordinaten.
    func pose(_ i: Int, rest: SIMD3<Float>, light: Float, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, share: Float) -> (SIMD3<Float>, Float) {
        let k = Self.ease(amount) * weight * share
        guard k > 0.001, i < count else { return (rest, light) }
        let d = dancers[i], v = x * d.pos.x + y * d.pos.y + z * d.pos.z
        return (rest + (v - rest) * k, light + (d.light - light) * k)
    }

    /// Alle Tänzer samt Lichtspur, erst die Punkte der Kugel, dann der Staub: Platz auf dem Bildschirm, Ende der Spur,
    /// Helligkeit, zweite Gruppe (trägt die Farbe der Stimmung).
    func eachTrail(_ body: (_ dust: Bool, _ pos: SIMD3<Float>, _ tail: SIMD3<Float>, _ light: Float, _ second: Bool) -> Void) {
        for i in dancers.indices { body(i >= count, dancers[i].pos, dancers[i].tail, dancers[i].light, i % 2 == 1) }
    }
    var visible: Float { Self.ease(amount) * weight }
}
