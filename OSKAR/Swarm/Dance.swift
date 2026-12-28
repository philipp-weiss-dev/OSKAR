import Foundation

/// Ein einzelner Klang, live aus dem Ton gehört.
struct DanceHit: Sendable, Equatable {
    enum Kind: Sendable { case kick, snare, hat, note }
    var kind: Kind
    /// Wann er gespielt wurde (Sekunden seit dem Referenzdatum).
    var at: Double
    /// Wie stark, gemessen an den lautesten Stellen dieses Songs (0…1).
    var strength: Float
}

/// Wie ein Song klingt – daraus entsteht sein Tanzstil. Alles 0…1, laufend aus dem Ton gelernt.
struct DanceCharacter: Sendable, Equatable {
    /// Gewicht des Basses, Helligkeit (Höhen), Klänge pro Sekunde, Unterschied zwischen laut und leise.
    var depth: Float = 0.4, bright: Float = 0.35, density: Float = 0.35, punch: Float = 0.45
    /// Tongeschlecht: −1 Moll … 1 Dur, 0 = unbekannt.
    var major: Float = 0
    /// Wie viel davon schon gehört ist (0…1).
    var known: Float = 0

    /// Wie sehr der Song antreibt. Ohne bekanntes Tempo zählt nur der Klang.
    func drive(bpm: Double?) -> Float {
        let tempo = bpm.map { Float(min(1, max(0, ($0 - 70) / 80))) } ?? density
        return min(1, max(0, 0.38 * tempo + 0.34 * density + 0.16 * depth + 0.12 * punch))
    }

    /// Bewegung passend zum Klang – stufenlos statt aus wenigen festen Stilen.
    func motion(bpm: Double?) -> MusicMood.Motion {
        let a = drive(bpm: bpm), soft = 1 - a
        var m = MusicMood.Motion()
        m.speed = 0.5 + 1.35 * a
        m.chaos = 0.05 * max(0, a - 0.35)
        m.chaosRate = 0.4 + 1.2 * a
        m.sway = 0.02 + 0.03 * soft + 0.03 * depth
        m.swayRate = 0.14 + 0.9 * a
        m.swirl = 0.15 + 0.75 * soft * (1 - depth) + 0.4 * bright
        m.spread = 0.94 + 0.22 * bright + 0.08 * soft
        m.bob = 0.012 + 0.025 * a
        m.lift = 0.03 * major
        return m
    }
}

/// Die festen Eigenheiten eines Songs. Sie hängen nur am Song selbst: Beim nächsten Hören tanzt OSKAR ihn wieder so.
struct SignatureMoves: Sendable, Equatable {
    /// Gemischter Zufallswert des Songs.
    private(set) var mix: UInt64 = 0
    /// Drehrichtung (−1 / 1) und Zahl der Blütenblätter bzw. Spiralarme (3…6).
    var side: Float = 1
    var lobes: Float = 5

    init() {}
    init(seed: UInt64) {
        // Bits gut durchmischen, damit ähnliche Titel nicht dasselbe ergeben
        var z = seed &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        mix = z
        side = (z >> 24) & 1 == 0 ? 1 : -1
        lobes = Float(3 + (z >> 32) % 4)
    }

    /// Eigene Vorliebe dieses Songs (0 = gern … 1 = ungern).
    func taste(_ f: DanceFormation) -> Float { Float((mix &* UInt64(2 * f.rawValue + 1)) >> 59) / 31 }

    /// Womit dieser Song tanzt: drei Arten, sich in sich selbst zu winden, und drei weitere Schwarm-Bewegungen – oder drei Figuren –, passend zu Stimmung und Antrieb, bei jedem Song anders gemischt.
    func formations(drive: Float, mood: DanceMood, figures: Bool, winding: DanceWinding = DanceWinding()) -> [DanceFormation] {
        func cost(_ f: DanceFormation) -> Float {
            // Ein Herz nur, wenn der Song wirklich romantisch ist
            if f == .heart, mood.likes(f) < 0.3 { return 99 }
            // Wie er sich windet, entscheidet vor allem der Klang, nur ein Rest ist Eigenheit des Songs
            if f.isWinding { return 0.5 * abs(f.energy - drive) + 0.35 * taste(f) - 0.25 * mood.likes(f) - 1.7 * winding.suits(f) }
            return 0.7 * abs(f.energy - drive) + 1.0 * taste(f) - 0.75 * mood.likes(f)
        }
        func best(_ fits: (DanceFormation) -> Bool) -> [DanceFormation] { Array(DanceFormation.allCases.filter(fits).sorted { cost($0) < cost($1) }.prefix(3)) }
        return figures ? best { $0.isFigure } : best { $0.isWinding } + best { !$0.isWinding && !$0.isFigure }
    }

    /// Fester Wert aus Titel und Interpret (`Hasher` wäre bei jedem Start anders).
    static func seed(title: String, artist: String) -> UInt64 {
        "\(title)|\(artist)".lowercased().utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }
}

/// Wie sich der Schwarm zu genau dieser Musik windet: auf welche Art, wie stark und wie fein. Alles folgt dem Klang des Songs
/// und dem, was in den letzten Sekunden zu hören war – gleitend, denn einzelne Klänge sollen nichts anstoßen.
struct DanceWinding: Sendable, Equatable {
    /// Arten, sich zu winden: Schlängeln, Auswringen, Krümmen, Atmen, Tasten, Wickeln, Einschnüren.
    static let kinds = 7

    /// Wie weit er ausholt (0,45…1,25) und wie viele Windungen er schlägt (0,65…1,5).
    private(set) var power: Float = 0.9, fine: Float = 1
    /// Kleine Wellen auf den großen (0…1): Becken und schnelle Töne kräuseln ihn.
    private(set) var ripple: Float = 0
    /// Wie sehr er im Schlag schiebt statt gleichmäßig zu fließen (0…1).
    private(set) var push: Float = 0
    /// Wie gut jede Art gerade passt (0…1).
    private(set) var fits = SIMD8<Float>(repeating: 0.4)

    /// Klänge je Sekunde ohne Bass und Kick (höchstens 3).
    var notes: Float { min(3, note + high) }
    private var kick: Float = 0, high: Float = 0, note: Float = 0, low: Float = 0.3
    private var bass: Float = 0.4, busy: Float = 0.4, punch: Float = 0.45, bright: Float = 0.35, voice: Float = 0, drive: Float = 0.5

    /// `sound`: Klang des Songs; nil, solange vom neuen zu wenig gehört ist. `scale`: Tanzstil.
    mutating func listen(_ dt: Float, _ d: DanceFrame?, new hits: [DanceHit], sound: DanceCharacter?, drive goal: Float, loud: Float, voice sung: Float, resting: Float, scale: Float) {
        func follow(_ x: inout Float, _ goal: Float, _ rate: Float) { x += (goal - x) * (1 - exp(-dt * rate)) }
        guard let d else { return }   // Stille: Haltung bewahren
        // Klänge je Sekunde, über etwa drei Sekunden gezählt
        let keep = exp(-dt / 3); kick *= keep; high *= keep; note *= keep
        for h in hits { switch h.kind { case .kick: kick += 1 / 3; case .snare, .hat: high += 1 / 3; case .note: note += 1 / 3 } }
        follow(&low, d.low, 0.6); follow(&voice, sung, 1.5); follow(&drive, goal, 1.5)
        let k = min(1, kick / 4), h = min(1, high / 5), n = min(1, note / 3)
        if let c = sound {
            follow(&punch, c.punch, 0.6); follow(&bright, c.bright, 0.6)
            follow(&bass, 0.55 * c.depth + 0.45 * min(1, low * 1.8), 0.8)
            follow(&busy, 0.5 * c.density + 0.5 * min(1, (kick + high + note) / 9), 0.8)
        }
        follow(&power, max(0.45, min(1.25, (0.38 + 0.45 * drive + 0.50 * loud + 0.22 * bass + 0.3 * d.tension - 0.05 * resting) * scale)), 0.9)
        follow(&fine, max(0.65, min(1.5, 0.62 + 0.52 * busy + 0.30 * bright + 0.16 * h - 0.28 * bass)), 0.6)
        follow(&ripple, max(0, min(1, 0.7 * h + 0.5 * n + 0.5 * bright - 0.42)) * (1 - 0.6 * resting), 0.9)
        follow(&push, min(1, k * (0.25 + 1.0 * punch)) * (1 - resting), 0.8)
        fits = SIMD8(0.20 + 0.35 * n + 0.25 * h + 0.1 * busy,                         // Schlängeln: Melodie und Läufe
                     0.18 + 0.6 * d.tension + 0.65 * bass * (1 - 0.6 * bright),    // Auswringen: schwerer, dunkler Bass, Spannung
                     0.20 + 0.6 * (1 - drive) * (1 - busy) + 0.15 * (1 - loud),   // Krümmen: langsam und leer
                     0.15 + 0.55 * resting + 0.45 * (1 - busy) * (1 - k),    // Atmen: Pausen, Flächen
                     0.15 + 0.75 * voice + 0.2 * (1 - loud),                 // Tasten: Gesang führt den Kopf
                     0.15 + 0.50 * bass + 0.25 * loud,             // Wickeln: Bass, der trägt
                     0.10 + 0.75 * k * punch + 0.25 * drive, 0)              // Einschnüren: harte Kicks laufen als Wülste durch
    }

    /// Wie gut eine Bewegung, bei der er sich in sich selbst windet, zum Klang passt (0…1).
    func suits(_ f: DanceFormation) -> Float {
        let k = min(1, kick / 4), h = min(1, high / 5), n = min(1, note / 3)
        return switch f {
        case .coil: 0.7 * bass + 0.3 * (1 - busy)
        case .knot: 0.5 * k * (0.4 + punch) + 0.3 * drive + 0.2 * (1 - h)
        case .evert: 0.65 * voice + 0.35 * bright * (1 - punch) + 0.15
        case .braid: 0.55 * n + 0.3 * h + 0.2 * bright
        case .swirl: 0.65 * (1 - busy) + 0.3 * (1 - drive)
        case .tangle: 0.5 * busy + 0.35 * drive + 0.2 * h
        default: 0.4
        }
    }
}

/// Was OSKAR aus dem wirklich laufenden Ton heraushört. Alle Zeiten sind Sekunden seit dem Referenzdatum
/// (`Date.timeIntervalSinceReferenceDate`) und meinen den Moment, in dem der Ton abgespielt wurde.
struct DanceState: Sendable {
    /// Taktraster, aus den letzten Sekunden gelernt und in die Zukunft verlängert.
    var grid: BeatGrid?
    /// Wie sicher die Takt-Eins stimmt (0…1): Von 0,75 bis 0,9 blendet der Tanz ihre Betonung ein, darunter liegt sie zu oft daneben.
    var oneSure: Float = 0
    /// Letzter Drop und wie groß er ist (0…1: nach langer Pause größer).
    var dropAt: Double?
    var dropSize: Float = 1
    /// Bass und Schlagzeug seit diesem Zeitpunkt weg (nil = sind da oder waren nie da).
    var breakAt: Double?
    /// Wie präsent Gesang, Schlagzeug und Bass gerade sind (0…1).
    var vocals: Float = 0, drums: Float = 0, bass: Float = 0
    /// Klänge der letzten Sekunden, älteste zuerst.
    var hits: [DanceHit] = []
    /// Bass-, Mitten- und Gesamtpegel (0…1, gemessen am Song) und Spannung vor einem Drop, alle 20 ms.
    var levels: [Level] = []
    struct Level: Sendable, Equatable { var at: Double; var low: Float, mid: Float, all: Float, tension: Float, energy: Float = 0.6, ebb: Float = 0 }
    /// Kraft des laufenden Abschnitts, zuletzt gehört: überbrückt den Songwechsel, bis der neue Song Pegel liefert.
    var energy: Float = 0.6
    var character = DanceCharacter()
    var moves = SignatureMoves()
    /// Teil des Songs, der gerade läuft, und ob er schon einmal da war (`DanceRecall`).
    var section: DanceSection?
    /// Zuletzt etwas gehört – danach verfällt alles.
    var heardAt: Double = 0
    /// So viel später kommt der Ton im Ohr an (Kopfhörer, Lautsprecher) – der Tanz wartet so lange.
    var delay: Double = 0

    /// Ohne neuen Ton gilt das Gehörte noch so lange.
    static let memory = 2.5

    /// Ein Bild für den Schwarm. `nil`, wenn gerade nichts zu hören ist.
    func frame(at now: Double) -> DanceFrame? {
        let t = now - delay
        guard t - heardAt < Self.memory else { return nil }
        var f = DanceFrame(at: t, vocals: vocals, drums: drums, bass: bass)
        if let grid { f.beat = (Float(1 / grid.period), t - grid.origin); f.meter = grid.meter; f.oneSure = oneSure }
        if let d = dropAt, t >= d, t - d < DanceFrame.dropLength { f.dropAge = Float(t - d); f.dropSize = dropSize }
        if let d = dropAt, t >= d { f.sinceDrop = Float(t - d) }
        if let b = breakAt, t >= b { f.resting = true }
        // Mit Kopfhörern ist schon mehr zu hören, als gerade im Ohr ankommt – das bleibt bis dahin liegen
        f.hits = hits.filter { $0.at <= t && t - $0.at < 0.25 }
        if let l = levels.last(where: { $0.at <= t }), t - l.at < 0.5 { f.low = l.low; f.mid = l.mid; f.loud = l.all; f.tension = l.tension; f.energy = l.energy; f.ebb = l.ebb } else { f.energy = energy }
        f.hush = Float(max(0, t - heardAt))
        f.bpm = grid.map { 60 / $0.period }
        f.character = character; f.moves = moves; f.section = section
        return f
    }

    /// Bewegung, falls zum Song keine Stimmung bekannt ist (Apple Music, ohne Spotify-Anmeldung). Der eigentliche Stil
    /// kommt dann aus `character`.
    var mix: MoodMix {
        character.mood(bpm: grid.map { 60 / $0.period })
    }
}

/// Tanz-Vorgaben für genau ein Bild.
struct DanceFrame {
    static let dropLength = 3.0
    /// Moment im Ton, der gerade im Ohr ankommt.
    var at: Double = 0
    /// Schläge pro Sekunde und Sekunden seit einer Takt-Eins.
    var beat: (hz: Float, position: Double)?
    var meter = 4
    /// Wie sicher die Takt-Eins stimmt (0…1).
    var oneSure: Float = 0
    var bpm: Double?
    /// Sekunden seit dem Drop (nur kurz danach) und seine Größe.
    var dropAge: Float?
    var dropSize: Float = 1
    /// Sekunden seit dem letzten Drop, solange der Song läuft.
    var sinceDrop: Float?
    /// Break: Bass und Schlagzeug sind weg.
    var resting = false
    /// So lange ist schon gar nichts mehr zu hören (Sekunden): Pause im Song, sein Ende oder die Lücke zum nächsten.
    var hush: Float = 0
    /// Der Song blendet gerade aus (0…1).
    var ebb: Float = 0
    /// Wie präsent Gesang, Schlagzeug und Bass gerade sind (0…1, alle paar Sekunden neu).
    var vocals: Float = 0, drums: Float = 0, bass: Float = 0
    /// Klänge der letzten Viertelsekunde – der Schwarm nimmt jeden nur einmal.
    var hits: [DanceHit] = []
    var low: Float = 0, mid: Float = 0, loud: Float = 0, tension: Float = 0
    /// Kraft des Abschnitts im Vergleich zum ganzen Song (0…1): leise Strophe etwa 0,45, Refrain 0,8 bis 1. Anders als `loud`
    /// gewöhnt sie sich nicht an leise Stellen und ändert sich nur langsam.
    var energy: Float = 0.6
    /// Ist zum Song selbst schon eine Stimmung bekannt (Titel)? Dann prägt sein Klang den Stil nur zur Hälfte.
    var titled = false
    /// Stimmung des laufenden Song-Abschnitts laut Titel; `nil`, wenn unbekannt.
    var mood: MoodMix?
    var character = DanceCharacter()
    var moves = SignatureMoves()
    /// Der Abschnitt des Songs, der gerade läuft, und zum wievielten Mal.
    var section: DanceSection?
}

/// Gerades Taktraster: eine Takt-Eins, Abstand der Schläge, Schläge pro Takt.
struct BeatGrid: Sendable, Equatable {
    var origin: Double
    var period: Double
    var meter: Int

    var bar: Double { period * Double(meter) }

    /// Legt eine Gerade durch erkannte Schläge. `nil`, wenn sie nicht gleichmäßig genug sind – lieber kein Takt als ein falscher.
    static func fit(beats: [Double], bars: [Double]) -> BeatGrid? {
        let beats = beats.sorted()
        guard beats.count >= 6 else { return nil }
        let gaps = zip(beats.dropFirst(), beats).map { $0 - $1 }.sorted()
        let gap = gaps[gaps.count / 2]
        guard gap > 60.0 / 220, gap < 60.0 / 40 else { return nil }
        // Zählnummer je Schlag; ausgelassene Schläge überspringen
        var k = [0.0]
        for (a, b) in zip(beats.dropFirst(), beats) { k.append(k.last! + max(1, ((a - b) / gap).rounded())) }
        let n = Double(beats.count)
        let mk = k.reduce(0, +) / n, mb = beats.reduce(0, +) / n
        let period = zip(k, beats).reduce(0) { $0 + ($1.0 - mk) * ($1.1 - mb) } / k.reduce(0) { $0 + ($1 - mk) * ($1 - mk) }
        let start = mb - period * mk
        let off = zip(k, beats).map { abs($1 - (start + period * $0)) }.sorted()
        guard period > 0, off[off.count / 2] < period * 0.08 else { return nil }

        // Takt-Eins: der Rest, auf den die meisten erkannten Taktanfänge fallen
        let barGaps = zip(bars.dropFirst(), bars).map { $0 - $1 }.sorted()
        let counted = barGaps.isEmpty ? 4 : Int((barGaps[barGaps.count / 2] / period).rounded())
        let meter = (2...7).contains(counted) ? counted : 4
        var votes = [Int](repeating: 0, count: meter)
        for b in bars {
            let i = Int(((b - start) / period).rounded())
            votes[((i % meter) + meter) % meter] += 1
        }
        let one = votes.indices.max { votes[$0] < votes[$1] } ?? 0
        // Anker nah am Ende des Fensters, damit der Fehler beim Verlängern klein bleibt
        let last = Int(k.last!)
        let anchor = last - (((last - one) % meter) + meter) % meter
        return BeatGrid(origin: start + period * Double(anchor), period: period, meter: meter)
    }

    /// Passen die Schläge (nicht unbedingt die Takt-Eins) von `new` auf dieses Raster?
    func sameBeat(as new: BeatGrid) -> Bool {
        guard abs(new.period - period) < period * 0.02 else { return false }
        let d = (new.origin - origin) / period
        return abs(d - d.rounded()) < 0.2
    }

    /// Neues Raster übernehmen, ohne die Zählung zu verlieren: Bewegungen über zwei Takte springen sonst.
    /// `keepOne`: an der bisherigen Takt-Eins festhalten, auch wenn die neue anders liegt.
    func adopting(_ new: BeatGrid, keepOne: Bool) -> BeatGrid {
        guard sameBeat(as: new), new.meter == meter || keepOne else { return new }
        var g = new
        g.meter = meter
        var beats = Int(((new.origin - origin) / period).rounded())
        if keepOne { let r = ((beats % meter) + meter) % meter; g.origin -= Double(r) * new.period; beats -= r }
        guard beats % meter == 0 else { return new }
        if (beats / meter) % 2 != 0 { g.origin -= g.bar }
        return g
    }
}
