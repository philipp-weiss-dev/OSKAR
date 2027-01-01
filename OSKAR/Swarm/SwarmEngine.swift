import Foundation
import simd
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Was OSKAR gerade tut – steuert die Schwarmbewegung.
enum SwarmMode: String, CaseIterable, Sendable {
    case idle, listening, thinking, speaking
}

/// Geteilter, nicht-beobachteter Zustand, den der Renderer jedes Frame liest.
/// Bewusst kein @Observable, damit Audio-Pegel-Updates keine SwiftUI-Re-Renders auslösen.
final class SwarmSignal: @unchecked Sendable {
    static let shared = SwarmSignal()
    var mode: SwarmMode = .idle
    /// 0…1, Lautstärke von Mikrofon (listening) oder Sprachausgabe (speaking).
    var level: Float = 0
    /// Kurzer Impuls, z. B. pro gesprochenem Wort.
    func pulse(_ amount: Float = 0.6) { level = max(level, amount) }

    /// Grundfarbe der Wolke – die der sprechenden Persona (OSKAR: Blau).
    var color = Persona.RGB.oskar
    /// Seit wann eine andere Persona übernommen hat – der Schwarm wirbelt dann einmal in sich, während er die Farbe wechselt.
    private(set) var turnedAt = Date.distantPast
    /// Die Farbe kippt erst mitten im Wirbel, wenn er am engsten ist.
    var holdsColor: Bool { Date().timeIntervalSince(turnedAt) < 0.7 }
    func turn(to c: Persona.RGB) { color = c; turnedAt = Date() }
    /// Vorschau beim Einstellen einer Persona (überdeckt `color`, solange gesetzt).
    var previewColor: Persona.RGB?

    /// Stimmungsverlauf des gerade laufenden Songs (nil = keine Musik). Der Schwarm bewegt sich im Ruhemodus
    /// passend zum Abschnitt, der gerade läuft.
    var musicTimeline: MoodTimeline? { didSet { timelineID &+= 1 } }
    private var timelineID = 0
    /// Position im laufenden Song (Sekunden) und wann sie gemessen wurde – daraus ergeben sich Abschnitt und Takt.
    var songPosition: (seconds: Double, at: Date)?

    /// Stimmung an der aktuellen Songstelle (ohne bekannte Position die des ganzen Songs).
    /// Setzen ersetzt den Verlauf durch eine einzige Stimmung.
    var musicMood: MoodMix? {
        get { musicNow()?.mix }
        set { musicTimeline = newValue.map { MoodTimeline(single: $0) } }
    }

    /// Was aus dem echten Ton herausgehört wird (nur Mac, wenn eingeschaltet). Hat Vorrang vor geschätztem Takt und Umschwüngen.
    /// Wird pro Bild gefragt, damit ein Drop sofort ankommt.
    var danceSource: (@Sendable () -> DanceState)?
    /// So viel später kommt der Ton im Ohr an.
    var danceDelay: Double = 0
    /// Tanzstil aus den Einstellungen.
    var danceOptions = DanceShow.Options()
    /// Wie lebendig er außerhalb des Tanzes ist (Einstellungen).
    var liveliness = Prefs.liveliness
    var dance: DanceState? {
        guard var d = danceSource?() else { return nil }
        d.delay = danceDelay
        return d
    }
    func danceFrame(at now: Date = Date()) -> DanceFrame? { dance?.frame(at: now.timeIntervalSinceReferenceDate) }

    /// Anzeige der aktuellen Song-Stimmung (Abschnitt, falls der Song einen Verlauf hat).
    var musicLabel: String? { musicTimeline?.label(at: songPosition.map { $0.seconds + Date().timeIntervalSince($0.at) }) }

    /// Aktueller Takt: Schläge pro Sekunde und Position im Taktraster. `nil`, wenn Tempo oder Position fehlen.
    var beatClock: (hz: Float, position: Double)? { musicNow()?.beat }

    /// Was der Schwarm an der aktuellen Songstelle tanzt.
    struct MusicNow {
        let mix: MoodMix
        /// Abschnitt im Verlauf (−1 = Position unbekannt).
        let index: Int
        /// Gerade über eine harte Grenze (Drop, Break) gesprungen → schnell statt weich überblenden.
        let cut: Bool
        let beat: (hz: Float, position: Double)?
    }

    /// So lange nach einer harten Grenze wird schnell überblendet.
    static let cutWindow: Double = 0.45

    /// Abschnitt, Mischung und Takt jetzt – ohne Nebenwirkungen, billig genug für jedes Frame.
    /// Die Position wird zwischen zwei Abfragen hochgerechnet; hinter dem Songende gilt der letzte Abschnitt.
    func musicNow(at now: Date = Date()) -> MusicNow? {
        guard let tl = musicTimeline else { return nil }
        guard let p = songPosition else { return MusicNow(mix: tl.overall, index: -1, cut: false, beat: nil) }
        let pos = p.seconds + now.timeIntervalSince(p.at)
        let i = tl.index(at: pos)
        let s = tl.sections[i]
        let cut = s.sharp && pos >= s.start && pos - s.start < Self.cutWindow
        return MusicNow(mix: s.mix, index: i, cut: cut, beat: tl.bpm(at: i).map { ($0 / 60, pos - tl.beatOrigin(i)) })
    }

    private var accentKey = -1
    private var accentAt = Date.distantPast
    /// Wie `musicNow`, setzt aber an einer harten Grenze einmal einen kurzen, zur neuen Stimmung passenden
    /// Gefühls-Akzent – nur im Ruhemodus und wenn OSKAR nicht gerade selbst ein Gefühl zeigt. Vom Renderer pro Frame.
    /// `heard`: Ist der echte Ton bekannt, gelten dessen Takt und Umschwünge statt der geschätzten.
    func musicFrame(heard: DanceFrame? = nil) -> MusicNow? {
        let now = Date()
        if let heard {
            let m = musicNow(at: now)
            guard let mix = m?.mix ?? dance?.mix else { return nil }
            return MusicNow(mix: mix, index: m?.index ?? -1, cut: false, beat: heard.beat)
        }
        guard let m = musicNow(at: now) else { return nil }
        let key = timelineID &* 64 &+ m.index
        if m.cut, mode == .idle, currentEmotion == .neutral,
           key != accentKey || now.timeIntervalSince(accentAt) > 20, let mood = m.mix.parts.first?.mood {
            accentKey = key; accentAt = now
            feel(mood.accent, hold: 1.5)  // kurz: ein Aufatmen bzw. Aufleuchten, kein Stimmungswechsel
        }
        return m
    }

    private var emotion: Emotion = .neutral
    private var emotionUntil = Date.distantPast
    /// Gefühl setzen; nach `hold` Sekunden kehrt der Schwarm zu neutral zurück.
    func feel(_ e: Emotion, hold: TimeInterval = 10) {
        emotion = e
        emotionUntil = Date().addingTimeInterval(hold)
    }
    /// Aktuelle Emotion verlängern (z. B. nach dem Sprechen noch kurz nachklingen lassen).
    func linger(_ hold: TimeInterval) {
        if Date() < emotionUntil { emotionUntil = Date().addingTimeInterval(hold) }
    }
    var currentEmotion: Emotion { Date() < emotionUntil ? emotion : .neutral }

    /// Grundstimmung (über Stunden, siehe `MoodState`) – so sieht „neutral“ gerade aus. Sehr dezent.
    var baseline = Emotion.Feel()

    // MARK: Körpersprache

    /// Einmalige Gesten, die der Renderer beim nächsten Bild abholt.
    enum Gesture: Equatable {
        /// Luft holen vor dem Antworten – Tiefe 0…1 (länger erwartete Antwort = tiefer). Gehalten, bis danach gesprochen
        /// wird, höchstens `hold` Sekunden.
        case inhale(Float, hold: Float = 2.5)
        /// Kleines Nicken beim Zuhören.
        case nod
        /// Erster Gedanke ist da („Aha“): kurzes Aufleuchten.
        case aha
        /// Aufmerken: jemand fängt an zu sprechen, jemand kommt zurück.
        case perk
        /// Lachen: ein paar leichte, schnelle Hüpfer.
        case laugh
        /// Etwas ist erledigt: reckt sich kurz.
        case done
        /// Etwas ging schief: sackt kurz zusammen und fängt sich.
        case failed
    }
    private var gestures: [Gesture] = []
    func gesture(_ g: Gesture) {
        gestures.append(g)
        if gestures.count > 12 { gestures.removeFirst(gestures.count - 12) }
    }
    /// Vom Renderer pro Bild: alle seit dem letzten Bild angefallenen Gesten.
    func takeGestures() -> [Gesture] {
        defer { gestures.removeAll() }
        return gestures
    }

    /// Wohin der Schwarm schauen soll (Bildschirmrichtung: x nach rechts, y nach oben, je etwa −1…1) und bis wann.
    /// Z. B. zum Mauszeiger oder kurz nach unten zum Eingabefeld. Sonst schaut er je nach Modus.
    private(set) var lookTarget: (point: SIMD2<Float>, until: Date)?
    func look(at p: SIMD2<Float>, hold: TimeInterval = 0.8) {
        lookTarget = (SIMD2(max(-1, min(1, p.x)), max(-1, min(1, p.y))), Date().addingTimeInterval(hold))
    }
    var currentLook: SIMD2<Float>? {
        guard let l = lookTarget, Date() < l.until else { return nil }
        return l.point
    }
    /// Wo das Gesicht des Nutzers gerade ist (gleiches Koordinatensystem; aus der Kamera, nur wenn sie ohnehin läuft).
    var face: (point: SIMD2<Float>, at: Date)?
    var currentFace: SIMD2<Float>? {
        guard let f = face, Date().timeIntervalSince(f.at) < 1.5 else { return nil }
        return f.point
    }

    /// Satzmelodie beim Sprechen: Tonhöhe relativ zum Stück (−1 tief … 1 hoch) und Betonung (0…1).
    /// Der Schwarm hebt und senkt sich mit der Stimme, wie ein Kopf beim Reden.
    var pitch: Float = 0
    var stress: Float = 0

    // MARK: Figuren

    private var shown: (figure: SwarmFigure, until: Date)?
    /// Laufender Timer, der hinter einer kürzer gezeigten Figur wartet und danach wiederkommt.
    private var timerBehind: (figure: SwarmFigure, until: Date)?

    /// Der Schwarm ordnet sich für `hold` Sekunden zu einer Figur und löst sich danach wieder zur Kugel auf.
    /// Eine neue Figur ersetzt die alte; ein noch laufender Timer kommt danach zurück.
    func show(_ figure: SwarmFigure, hold: TimeInterval) {
        guard Prefs.swarmFigures else { return }
        let now = Date()
        var until = now.addingTimeInterval(hold.isFinite ? max(0.5, min(24 * 3600, hold)) : 5)
        if case .timer(let end, _) = figure {
            guard end > now else { return }
            until = min(until, end.addingTimeInterval(0.8))   // den leeren Ring noch kurz stehen lassen
            timerBehind = nil
        } else if let s = shown, now < s.until, case .timer = s.figure {
            timerBehind = s
        }
        shown = (figure, until)
    }
    /// Aktuelle Figur wegnehmen (ein dahinter laufender Timer wird wieder sichtbar).
    func clearFigure() {
        shown = timerBehind
        timerBehind = nil
    }
    /// Timer gelöscht oder verschoben: seinen Ring nicht weiter zeigen, andere Figuren bleiben.
    func endTimer() {
        timerBehind = nil
        if case .timer = shown?.figure { shown = nil }
    }
    /// Die Arbeit an einem Werk ist vorbei; andere Figuren bleiben.
    func endWork() { if case .work = shown?.figure { clearFigure() } }
    /// Was gerade zu zeigen ist – vom Renderer pro Bild.
    func currentFigure(at now: Date = Date()) -> SwarmFigure? {
        if let s = shown, now < s.until { return s.figure }
        if let t = timerBehind, now < t.until { return t.figure }
        // Im offenen Werk trägt er dessen Form; kurze Zeichen (Haken, Wetter …) gehen vor und lösen sich dorthin auf
        if let f = workForm, f.kind != .kugel, seat != nil, Prefs.swarmFigures { return .form(f) }
        return nil
    }

    // MARK: Im Werk

    /// Form im offenen Werk (nil = keins offen oder dort kein Platz für ihn).
    @ObservationIgnored var workForm: SwarmForm?
    /// Farbton des offenen Werks – überdeckt so lange die Farbe der Persona.
    @ObservationIgnored var workColor: Persona.RGB?
    private var sparks: [SwarmSparks.Request] = []
    /// Funken von einer Fläche zum Schwarm (`inward`) oder von ihm dorthin; gleiches Koordinatensystem wie `canvas`.
    func spark(_ area: CGRect, inward: Bool, count: Int, delay: Float = 0) {
        guard sparks.count < 40 else { return }
        sparks.append(.init(area: area.offsetBy(dx: -canvas.minX, dy: -canvas.minY), inward: inward, count: count, delay: delay))
    }
    /// „Bewegung reduzieren“: Beim Bauen sitzt der Schwarm nur an seinem Platz.
    @ObservationIgnored var calmWork = false
    /// Ein Trupp beginnt an einem Teil: Das Werk deckt es im selben Takt auf.
    @ObservationIgnored var onWork: ((SwarmWorkshop.Start) -> Void)?
    /// Hier wurde im Werk beim Ausprobieren wirklich gedrückt (Schwarm-Einheiten).
    @ObservationIgnored private var presses: [SIMD2<Float>] = []
    func press(_ p: SIMD2<Float>) { if presses.count < 8 { presses.append(p) } }
    func takePresses() -> [SIMD2<Float>] { defer { presses.removeAll() }; return presses }
    func takeSparks() -> [SwarmSparks.Request] { defer { sparks.removeAll() }; return sparks }

    // MARK: Platz auf dem Bildschirm

    /// Fläche des großen Schwarms (meldet seine Ansicht).
    @ObservationIgnored var canvas = CGRect.zero
    /// Hierhin setzt er sich, solange daneben ein Werk zu sehen ist (nil = mitten im Bild), gleiches Koordinatensystem wie `canvas`.
    @ObservationIgnored var seat: CGRect?
    /// Anteil der kürzeren Seite seines Platzes, den er einnimmt.
    @ObservationIgnored var seatFill = 0.34
    /// Mitte (Anteil der Fläche) und Größe, die daraus folgen.
    var seatTarget: SIMD3<Float> {
        guard let r = seat, canvas.width > 20, canvas.height > 20 else { return SIMD3(0.5, 0.5, 1) }
        let fit = Float(min(r.width, r.height) * seatFill / (min(canvas.width, canvas.height) * 0.30))
        return SIMD3(Float((r.midX - canvas.minX) / canvas.width), Float((r.midY - canvas.minY) / canvas.height), max(0.05, min(1.3, fit)))
    }

    // MARK: Gewissheit

    private var certaintyValue: Float = 1
    private var certaintyUntil = Date.distantPast
    /// So lange dauert die Rückkehr zu 1, wenn die Haltezeit um ist.
    private static let certaintyEase: TimeInterval = 4
    /// Wie sicher sich OSKAR gerade ist (0 unsicher … 1 sicher): unsicher = etwas lockerer und matter.
    /// Kehrt nach der Haltezeit von selbst zu 1 zurück.
    var certainty: Float {
        get { certainty(at: Date()) }
        set { setCertainty(newValue, hold: 8) }
    }
    func setCertainty(_ value: Float, hold: TimeInterval) {
        certaintyValue = value.isFinite ? max(0, min(1, value)) : 1
        certaintyUntil = Date().addingTimeInterval(hold.isFinite ? max(0, min(600, hold)) : 8)
    }
    func certainty(at now: Date) -> Float {
        let over = max(0, now.timeIntervalSince(certaintyUntil)) / Self.certaintyEase
        return over >= 1 ? 1 : certaintyValue + (1 - certaintyValue) * Float(over)
    }

    // MARK: Fortfliegen und Ankommen

    /// Ob der Schwarm gerade hier ist. `trip` zählt jeden Aufbruch und jede Ankunft, damit der Renderer sie nur einmal ausführt.
    struct Presence: Equatable {
        var away = false
        var arriving = false
        var direction = SIMD2<Float>(1, 0)
        var trip = 0
    }
    /// Spätestens dann ist der Schwarm wieder da, auch wenn niemand `arrive` oder `resetPresence` ruft – außer `stayAway`
    /// schiebt es hinaus.
    static let longestAbsence: TimeInterval = 30
    private var presence = Presence()
    private var awaySince = Date.distantPast

    /// Der Schwarm strömt zum Bildschirmrand hinaus (x nach rechts, y nach oben) und bleibt weg, bis er zurückgeholt wird.
    func depart(toward d: SIMD2<Float>) {
        presence = Presence(away: true, direction: Self.unit(d), trip: presence.trip &+ 1)
        awaySince = Date()
    }
    /// Er ist weiterhin auf dem anderen Gerät: Frist neu beginnen. Holt niemanden fort, der schon wieder da ist.
    func stayAway() { if presence.away { awaySince = Date() } }
    /// Der Schwarm kommt von diesem Rand herein.
    func arrive(from d: SIMD2<Float>) {
        presence = Presence(arriving: true, direction: Self.unit(d), trip: presence.trip &+ 1)
    }
    /// Zurück zum Normalzustand – war er fort, kommt er dorther zurück, wohin er geflogen ist.
    func resetPresence() { presence.away = false; presence.arriving = false }
    /// Vom Renderer pro Bild. Nach `longestAbsence` ohne `stayAway` gilt der Schwarm als zurück.
    func currentPresence(at now: Date = Date()) -> Presence {
        var p = presence
        if p.away, now.timeIntervalSince(awaySince) > Self.longestAbsence || now < awaySince { p.away = false }
        return p
    }
    private static func unit(_ d: SIMD2<Float>) -> SIMD2<Float> {
        let len = simd_length(d)
        return len.isFinite && len > 1e-4 ? d / len : SIMD2(1, 0)
    }
}

/// Simuliert einen dreidimensionalen Partikelschwarm.
/// Jeder Modus ist ein Feld von Zielpositionen; Übergänge werden gewichtet überblendet,
/// und eine langsam driftende "Stimmung" sorgt dafür, dass keine Bewegung exakt wiederkehrt.
/// Eine weiche, langsam wandernde Verformung hält die Kugel organisch statt perfekt rund.
final class SwarmEngine {
    struct Particle {
        var pos: SIMD3<Float>
        /// Platz ohne Tanz: folgt seinem Ziel weich. `pos` ist derselbe Punkt in der Tanzhaltung dieses Bildes.
        var rest = SIMD3<Float>(repeating: 0)
        let home: SIMD3<Float>   // Punkt auf Einheitskugel
        let seed: Float
        let shell: Float          // individueller Radius 0.82…1.18
        let ring: Int             // Ring-Zugehörigkeit im Denk-Modus
        let speed: Float
        var brightness: Float = 0
    }

    struct Mood {
        var axis = SIMD3<Float>(0, 1, 0)
        var lobes: Float = 3
        var twist: Float = 1
        var turbulence: Float = 0.12
        var ringTilt: Float = 0.6
        /// Stärke der Formabweichung von der perfekten Kugel.
        var deform: Float = 0.1
        /// Ausrichtung der Verformung – wandert, damit die "Delle" mal hier, mal dort sitzt.
        var deformOffset = SIMD3<Float>(0, 0, 0)

        static func random() -> Mood {
            var m = Mood()
            m.axis = simd_normalize(SIMD3<Float>(.random(in: -0.6...0.6), 1, .random(in: -0.6...0.6)))
            m.lobes = .random(in: 2...6)
            m.twist = Bool.random() ? .random(in: 0.7...1.4) : -.random(in: 0.7...1.4)
            m.turbulence = .random(in: 0.07...0.18)
            m.ringTilt = .random(in: 0.9...1.6)
            m.deform = .random(in: 0.04...0.09)
            m.deformOffset = SIMD3(.random(in: -5...5), .random(in: -5...5), .random(in: -5...5))
            return m
        }

        mutating func approach(_ t: Mood, _ k: Float) {
            axis = simd_normalize(axis + (t.axis - axis) * k)
            lobes += (t.lobes - lobes) * k
            twist += (t.twist - twist) * k
            turbulence += (t.turbulence - turbulence) * k
            ringTilt += (t.ringTilt - ringTilt) * k
            deform += (t.deform - deform) * k
            deformOffset += (t.deformOffset - deformOffset) * k
        }
    }

    private(set) var particles: [Particle] = []
    private var weights: [SwarmMode: Float] = [.idle: 1, .listening: 0, .thinking: 0, .speaking: 0]
    private var mood = Mood.random()
    private var targetMood = Mood.random()
    private var nextMoodChange: Double = 0
    private(set) var time: Double = .random(in: 0...1000)
    private var smoothedLevel: Float = 0
    var lastFrame: Date?
    /// Angezeigte Grundfarbe – gleitet beim Persona-Wechsel sanft zur neuen.
    var shownColor: Persona.RGB?
    /// Weich überblendete Wirkung der aktuellen Emotion.
    private(set) var feel = Emotion.Feel()
    private var lastEmotion: Emotion = .neutral
    private var burst: Float = 0
    private var beatPhase: Float = 0
    /// Feldzeit – läuft je nach Emotion schneller oder langsamer.
    private var fieldTime: Double = .random(in: 0...1000)
    /// Kamerawinkel, ebenfalls emotionsabhängig schnell.
    private(set) var cameraTime: Double = .random(in: 0...1000)
    /// Aufsummierte Drehwinkel. Nie „Zeit × Tempo“ rechnen: Ändert sich das Tempo bei großer Zeit,
    /// springt der Winkel, die Punkte rasen um die Achse und ziehen sich zu einer Säule zusammen.
    private var idleSpin: Float = .random(in: 0...6.28)
    private var speakSpin: Float = .random(in: 0...6.28)
    /// Weich überblendete Bewegung zur Song-Stimmung (neutral, wenn keine Musik läuft).
    private(set) var motion = MusicMood.Motion()
    private var musicTime: Float = 0
    private var swayPhase: Float = 0
    private var swirlPhase: Float = 0

    // MARK: Körper (Federn statt Überblenden – kleines Ausholen und Nachschwingen wie bei Lebewesen)

    /// Gedämpfte Feder: folgt dem Ziel mit leichtem Überschwingen, Stöße (`v`) wirken wie kurze Gesten.
    struct Spring {
        var x: Float = 0
        var v: Float = 0
        mutating func step(to target: Float, dt: Float, omega: Float, zeta: Float) {
            v += (omega * omega * (target - x) - 2 * zeta * omega * v) * dt
            x += v * dt
        }
    }
    /// Größe (relative Abweichung), Höhe (Nicken, Satzmelodie), Leuchten (Aha, Einatmen).
    private var bodyScale = Spring(), bodyY = Spring(), glow = Spring()
    private var lastMode: SwarmMode = .idle
    /// Luft holen: Hüllkurve 0…1, Tiefe, und ob noch auf den ersten Ton gewartet wird.
    private var breath: Float = 0
    private var breathDepth: Float = 0
    private var breathAge: Float = 99
    /// Lachen: Zeit seit Beginn (Sekunden), < 0 = lacht gerade nicht.
    private var laughAge: Float = -1
    private var lastStress: Float = 0

    /// Blickrichtung in Bildschirm-Koordinaten (x rechts, y oben, z zum Betrachter) – federnd wie ein Kopf.
    private var gaze = SIMD3<Float>(0, 0, 1)
    private var gazeVel = SIMD3<Float>(repeating: 0)
    /// Wie deutlich die „Vorderseite“ gerade ist (Zuhören/Sprechen klar, Ruhe kaum).
    private var focus = Spring()
    /// Beim Nachdenken schaut der Schwarm zur Seite – jedes Mal mal links, mal rechts.
    private var thinkSide: Float = 1
    /// Aufsummierte Phase der Denk-Ringe (Tempo schwankt – nie „Zeit × Tempo“ rechnen).
    private var thinkPhase: Float = 0
    /// Blickrichtung in Schwarm-Koordinaten (für dieses Bild).
    private var gazeWorld = SIMD3<Float>(0, 0, 1)

    // MARK: Figur, Gewissheit, Anwesenheit

    /// Jeder achte Punkt bleibt als zarte Kugel um die Figur – darin sind Zuhören und Sprechen weiter zu sehen.
    private static func staysSphere(_ i: Int) -> Bool { i % 8 == 0 }
    /// Zeit zum Sammeln bzw. Auflösen einer Figur.
    private static let gatherTime: Float = 1.3
    private var figure: SwarmFigure?
    /// Trupps, die beim Bauen eines Werks an dessen Umrissen arbeiten.
    private var workshop = SwarmWorkshop()
    func takeStarts() -> [SwarmWorkshop.Start] { workshop.takeStarts() }
    private var building: Bool { if case .work = figure { true } else { false } }
    /// Beim Zifferblatt: Minute, für die die Zeiger berechnet sind.
    private var figureMinute = 0
    /// Plätze je Partikel (Index wie `particles`): vorherige und aktuelle Figur und wie weit dazwischen überblendet ist.
    private var placesFrom: [SwarmFigure.Point] = []
    private var places: [SwarmFigure.Point] = []
    private var morph: Float = 1
    /// Welcher Partikel auf Platz k der aktuellen Figur sitzt.
    private var formOrder: [Int] = []
    /// 0 = Kugel, 1 = Figur (linear; je Punkt etwas versetzt und weich).
    private var gather: Float = 0
    /// Wie weit die Figur steht, für Lichtkern und Glühgröße.
    var figureAmount: Float { Self.smooth(gather) }

    /// Wo der Schwarm im Bild sitzt (Mitte als Anteil, Größe) – gleitet zum Ziel, statt zu springen.
    private(set) var seat = SIMD3<Float>(0.5, 0.5, 1)
    private var seatSpeed = SIMD3<Float>(repeating: 0)
    private var seatGoal = SIMD3<Float>(0.5, 0.5, 1)
    /// Wie fest er an seinem Platz hängt: Auf dem Weg zu einem neuen gleitet er, angekommen bleibt er daran (Scrollen, Atmen).
    private var seatHold: Float = 4.6
    func stepSeat(dt raw: Double, to goal: SIMD3<Float>) {
        let dt = Float(min(raw, 0.05))
        let jump = goal - seatGoal
        if simd_length(SIMD2(jump.x, jump.y)) > 0.09 || abs(jump.z) > 0.25 { seatHold = 4.6 }
        seatGoal = goal
        guard seat != goal else { seatHold = 20; return }
        seatHold = min(20, seatHold + dt * (simd_length(goal - seat) < 0.03 ? 40 : 3))
        let k = seatHold
        // Gedämpft ohne Überschwingen
        seatSpeed += ((goal - seat) * k * k - seatSpeed * 2 * k) * dt
        seat += seatSpeed * dt
        if simd_length(goal - seat) < 0.0004, simd_length(seatSpeed) < 0.002 { seat = goal; seatSpeed = SIMD3(repeating: 0) }
    }

    private(set) var certainty: Float = 1
    /// Atem, Haltung und kleine Handlungen außerhalb des Tanzes.
    private(set) var life = SwarmLife()

    /// Halbe Bildgröße in Schwarm-Einheiten (setzt der Renderer) – so weit müssen die Punkte fliegen, um draußen zu sein.
    var viewExtent = SIMD2<Float>(2.7, 1.7)
    private static let travelTime: Float = 1.7
    private var awayAmount: Float = 0
    private var awayDirection = SIMD2<Float>(1, 0)
    private var lastTrip: Int?
    /// Ankunft, obwohl der Schwarm noch da ist: erst kurz ausblenden, dann von außen hereinkommen.
    private var pendingArrival: SIMD2<Float>?
    /// Allgemeine Sichtbarkeit (nur beim Übergang vor einer Ankunft unter 1).
    private(set) var veil: Float = 1
    /// 1 = da, 0 = fort (für den Lichtkern).
    var presence: Float { (1 - Self.smooth(min(1, awayAmount * 1.4))) * veil }

    /// Kamerawinkel (Gieren, Nicken), aus denen der Renderer projiziert.
    var cameraAngles: (yaw: Float, pitch: Float) {
        let t = Float(cameraTime)
        return (t * 0.07, 0.28 * sin(t * 0.05))
    }
    /// Blickrichtung auf dem Bildschirm (für den Lichtkern) und wie deutlich sie ist.
    var gazeOnScreen: SIMD2<Float> { SIMD2(gaze.x, gaze.y) * max(0, focus.x) }
    /// Größe und Höhe des Körpers (für den Lichtkern).
    var bodyScaleFactor: Float { 1 + bodyScale.x }
    /// Verschiebung durch die Haltung (für den Lichtkern).
    var lifeShift: SIMD2<Float> { life.shift * (1 - dance.visible) * (1 - figureAmount) * (1 - hostAmount) }
    var bodyLift: Float { bodyY.x }
    var glowBoost: Float { max(-0.3, glow.x) }

    /// `dust`: feine Punkte, die nur beim Tanzen dazukommen.
    init(count: Int = 560, dust: Int = 0) {
        dance = DanceShow(count: count, dust: dust)
        let golden = Float.pi * (3 - sqrt(5))
        particles = (0..<count).map { i in
            let y = 1 - (Float(i) / Float(count - 1)) * 2
            let r = sqrt(max(0, 1 - y * y))
            let theta = golden * Float(i)
            let home = SIMD3<Float>(cos(theta) * r, y, sin(theta) * r)
            return Particle(
                pos: home * Float.random(in: 0.2...0.6),
                home: home,
                seed: .random(in: 0...1),
                shell: .random(in: 0.82...1.18),
                ring: Int.random(in: 0..<4),
                speed: .random(in: 0.6...1.4)
            )
        }
        for i in particles.indices { particles[i].rest = particles[i].pos }
    }

    var level: Float { smoothedLevel }
    func weight(_ m: SwarmMode) -> Float { weights[m] ?? 0 }

    /// Vielfaches des Takts (¼, ½, 1, 2 …), das der gewünschten Frequenz am nächsten liegt.
    static func beatMultiple(for wanted: Float, beatHz: Float, options: [Float] = [0.25, 0.5, 1, 2]) -> Float {
        guard beatHz > 0, wanted > 0 else { return 1 }
        return options.min { abs(log2(beatHz * $0 / wanted)) < abs(log2(beatHz * $1 / wanted)) } ?? 1
    }

    /// Körpersprache für ein Bild: Gesten, Blickziele und Satzmelodie (siehe `SwarmSignal`).
    struct Cues {
        var gestures: [SwarmSignal.Gesture] = []
        /// Ausdrückliches Blickziel (Mauszeiger, Eingabefeld).
        var look: SIMD2<Float>?
        /// Gesicht des Nutzers (Kamera).
        var face: SIMD2<Float>?
        var pitch: Float = 0
        var stress: Float = 0
        /// So sieht „neutral“ in der aktuellen Grundstimmung aus.
        var baseline = Emotion.Feel()
        /// Figur, zu der sich der Schwarm ordnen soll (nil = Kugel).
        var figure: SwarmFigure?
        /// Beim Bauen ohne schwirrende Trupps.
        var calm = false
        var presses: [SIMD2<Float>] = []
        var certainty: Float = 1
        var presence = SwarmSignal.Presence()
        /// Drop, Break und Gesang aus dem echten Ton.
        var dance: DanceFrame?
        var danceOptions = DanceShow.Options()
        var liveliness = Liveliness.natuerlich
        /// Für Timer und Uhr.
        var now = Date()
        /// Offene Tafel, um die er sich legt (nil = keine).
        var host: Host?
        /// Beginn des letzten Persona-Wechsels.
        var turnedAt = Date.distantPast
    }

    /// Fläche der Tafel in Schwarm-Einheiten auf dem Bildschirm und der Ort, an dem gerade geschrieben wird.
    struct Host { var center: SIMD2<Float>; var half: SIMD2<Float>; var pen: SIMD2<Float>? }

    /// `musicCut`: gerade über eine harte Song-Grenze (Drop, Break) gesprungen → Stimmung kurz schnell überblenden.
    func step(dt rawDt: Double, mode: SwarmMode, level: Float, emotion: Emotion = .neutral, music: MoodMix? = nil,
              musicCut: Bool = false, beat: (hz: Float, position: Double)? = nil, cues: Cues = Cues()) {
        let dt = Float(min(rawDt, 1.0 / 20.0))
        time += Double(dt)

        // Emotion weich überblenden; beim Wechsel kurz aufblähen (Überraschung am stärksten).
        // Ohne ausdrückliches Gefühl gilt die Grundstimmung (ändert sich über Stunden, kaum sichtbar).
        if emotion != lastEmotion {
            burst = max(burst, emotion.feel.burst)
            lastEmotion = emotion
        }
        feel.approach(emotion == .neutral ? cues.baseline : emotion.feel, 1 - exp(-dt * 1.8))
        burst *= exp(-dt * 2.2)
        stepBody(dt: dt, mode: mode, cues: cues)
        if let beat {
            // Emotions-Rhythmus (Hüpfen, Herzschlag, Wogen) auf den Songtakt legen: passendes Vielfaches des Takts
            // wählen und die Phase sanft auf die Songposition ziehen – so fallen Impulse auf die Schläge.
            let k = Self.beatMultiple(for: feel.rate, beatHz: beat.hz)
            let target = Float((beat.position * Double(beat.hz * k)).truncatingRemainder(dividingBy: 1))
            beatPhase = (beatPhase + dt * beat.hz * k).truncatingRemainder(dividingBy: 1)
            var err = target - beatPhase
            err -= err.rounded()            // auf −0,5…0,5 Zyklen
            beatPhase += err * min(1, dt * 3)
        } else {
            // Kein Metronom: Lebendiges schwankt leicht im Takt (wie die Variabilität eines Herzschlags).
            // Mehrere langsame, nicht im Verhältnis stehende Schwingungen – wiederholt sich praktisch nie.
            let tm = Float(time.truncatingRemainder(dividingBy: 100_000))
            let drift = 0.5 * sin(tm * 0.37) + 0.3 * sin(tm * 0.91 + 1.3) + 0.2 * sin(tm * 2.3 + 0.4)
            beatPhase = (beatPhase + dt * feel.rate * (1 + 0.08 * drift)).truncatingRemainder(dividingBy: 1000)
        }
        fieldTime += Double(dt * feel.speed * (1 - 0.5 * rest))
        cameraTime += Double(dt * (0.6 + 0.4 * feel.speed))
        let t = Float(fieldTime.truncatingRemainder(dividingBy: 10_000))
        let pulse = emotionPulse()
        // Song-Stimmung langsam überblenden (ca. 2 s), damit Song- und Abschnittswechsel weich wirken;
        // an einer harten Grenze (Drop, Break) in ca. 0,4 s, damit der Umschwung sichtbar sitzt
        let turned = musicCut || (cues.dance?.dropAge ?? 9) < 0.45 || (cues.dance?.resting == true && rest < 0.5)
        motion.approach(style(music, cues.dance), 1 - exp(-dt * (turned ? 7 : 0.8)))

        // Pegel glätten (schnell rauf, langsam runter)
        let k: Float = level > smoothedLevel ? 18 : 4
        smoothedLevel += (level - smoothedLevel) * (1 - exp(-dt * k))

        // Stimmung driftet – neue Zielstimmung alle 6–12 s
        if time > nextMoodChange {
            targetMood = .random()
            nextMoodChange = time + .random(in: 6...12)
        }
        mood.approach(targetMood, 1 - exp(-dt * 0.35))

        // Modus-Gewichte überblenden
        for m in SwarmMode.allCases {
            let target: Float = (m == mode) ? 1 : 0
            weights[m, default: 0] += (target - weights[m, default: 0]) * (1 - exp(-dt * 2.2))
        }
        let wI = weights[.idle]!, wL = weights[.listening]!, wT = weights[.thinking]!, wS = weights[.speaking]!
        let total = max(0.0001, wI + wL + wT + wS)

        // Song-Stimmung wirkt nur im Ruhemodus. Alle Winkel/Phasen werden aufsummiert (nie Zeit × Tempo).
        let viz = wI / total
        // Im Break kommt die Drehung fast zur Ruhe (Stand vom letzten Bild – ändert sich langsam)
        let idleSpeed = (1 + viz * (motion.speed - 1)) * (1 - 0.7 * rest)
        idleSpin += dt * feel.speed * idleSpeed * 0.12 * mood.twist
        speakSpin += dt * feel.speed * 0.22 * mood.twist
        musicTime += dt * motion.chaosRate * viz * (1 - 0.7 * rest)
        if let beat, viz > 0.01 {
            // Wogen der Musik ebenfalls im Takt (ganze Takte bzw. halbe/doppelte)
            let k = Self.beatMultiple(for: motion.swayRate, beatHz: beat.hz, options: [0.125, 0.25, 0.5, 1])
            let target = Float((beat.position * Double(beat.hz * k)).truncatingRemainder(dividingBy: 1)) * 2 * .pi
            swayPhase = (swayPhase + dt * beat.hz * k * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
            var err = (target - swayPhase) / (2 * .pi)
            err -= err.rounded()
            swayPhase += err * 2 * .pi * min(1, dt * 2)
        } else {
            swayPhase += dt * motion.swayRate * 2 * .pi * viz
        }
        stepDance(dt: dt, cues.dance, viz, cues.danceOptions)
        swirlPhase += dt * (motion.swirl * 0.8 * (1 - 0.8 * rest) + 1.5 * dropGlow) * viz
        // Denk-Ringe: langsamer als ein Ladekreisel und im Tempo unregelmäßig – mal stockend, mal flüssiger
        let tm = Float(time.truncatingRemainder(dividingBy: 100_000))
        thinkPhase += dt * feel.speed * (0.62 + 0.28 * (0.6 * sin(tm * 0.21) + 0.4 * sin(tm * 0.57 + 2)))
        // Getanzt wird darüber (`DanceShow`); hier geht es nur um die Kugel darunter
        let pull = 5.5 + 10 * motion.chaos * viz + 2.5 * dancing * viz
        let follow = 1 - exp(-dt * pull)
        let lvl = smoothedLevel

        stepFigure(dt: dt, cues: cues)
        stepTurn(dt: dt, cues.turnedAt)
        stepHost(dt: dt, cues.host, lvl)
        stepPresence(dt: dt, cues.presence)
        life.step(dt, .init(mode: mode, level: lvl, pitch: cues.pitch, emotion: emotion, feel: feel,
                            company: !cues.gestures.isEmpty || cues.look != nil || cues.face != nil,
                            idea: cues.gestures.contains(.aha), done: cues.gestures.contains(.done), failed: cues.gestures.contains(.failed),
                            busy: dance.visible > 0.01 || music != nil || cues.figure != nil || cues.host != nil || awayAmount > 0), cues.liveliness)
        // Tanzt er ganz, bestimmt der Tanz die Haltung
        let posture = dance.visible < 0.999 ? life.pose(toWorld.x, toWorld.y, toWorld.z) : nil
        let rings = cues.liveliness == .ruhig
        certainty += (max(0, min(1, cues.certainty)) - certainty) * (1 - exp(-dt * 1.6))
        if certainty > 0.999 { certainty = 1 }
        let unsure = 1 - certainty
        let elapsed = figure?.elapsed(at: cues.now) ?? 0
        let figured = gather > 0 && places.count == particles.count
        // Zuhören und Sprechen: die Kugel um die Figur leuchtet auf, in Ruhe tritt sie zurück
        var auraBright = 1 - figureAmount * (0.72 - 0.4 * (wL + wS) / total)
        // Zwischen Balken und auf einer Linie wäre die Kugel im Weg
        if case .form(let f) = figure, f.kind == .balken || f.kind == .linie { auraBright *= 1 - 0.75 * figureAmount }

        // Trupps sind flink: Ihre Punkte müssen dichter dranbleiben
        let building = building, nimble = building ? max(follow, 1 - exp(-dt * 10)) : follow
        for i in particles.indices {
            let p = particles[i]
            var sum = SIMD3<Float>(repeating: 0)
            var radius: Float = 0
            var bright: Float = 0
            let hosted: Float = hosting > 0 ? Self.stagger(hosting, delay: p.seed, spread: 0.5) : 0
            if hosted > 0.999 {
                let (spot, light, quick) = hostSpot(i, p, t, lvl)
                settle(i, to: spot, bright: light, quick ? max(follow, 1 - exp(-dt * 15)) : follow, dances: 0)
                continue
            }
            let gathered: Float = figured && (building || !Self.staysSphere(i)) ? Self.stagger(gather, delay: p.seed, spread: 0.35) : 0
            if gathered > 0.999 {
                // Punkt steht ganz in der Figur – die Kugelbewegung muss dafür nicht gerechnet werden
                let (spot, light) = figureSpot(i, p, t, lvl, elapsed)
                // Beim Umplanen fliegen sie hinüber, statt zu springen
                settle(i, to: spot, bright: light, building ? min(nimble, 5 * dt / max(0.001, simd_distance(spot, p.rest))) : follow, dances: 0)
                continue
            }
            func add(_ r: (SIMD3<Float>, Float), _ w: Float) {
                sum += r.0 * w; radius += simd_length(r.0) * w; bright += r.1 * w
            }
            if wI > 0.005 { add(idle(p, t), wI) }
            if wL > 0.005 { add(listening(p, t, lvl), wL) }
            if wT > 0.005 { add(rings ? thinking(p, t) : musing(p, t), wT) }
            if wS > 0.005 { add(speaking(p, t, lvl), wS) }
            // Richtung mitteln, Abstand zur Mitte separat mitteln → beim Moduswechsel
            // fällt die Wolke nicht in sich zusammen (Mittel gegenüberliegender Punkte ≈ 0).
            let dirLen = simd_length(sum)
            var target = dirLen > 0.0001 ? sum / dirLen * (radius / total) : p.rest
            target = applyFeel(target, p, t, pulse)
            target = applyMusic(target, p, viz)
            if unsure > 0 {
                // Unsicher: die Schale lockert sich etwas und leuchtet weicher – es bleibt eine Kugel
                target *= 1 + unsure * ((p.shell - 1) * 0.7 + 0.03 * sin(t * 0.8 + p.seed * 50))
                bright *= 1 - 0.34 * unsure
            }
            if let posture { target = posture(target) }
            let (body, shine) = applyBody(target)
            var light = bright / total * feel.bright * shine * life.light
            if gathered > 0 {
                let (spot, figureLight) = figureSpot(i, p, t, lvl, elapsed)
                settle(i, to: body + (spot - body) * gathered, bright: light + (figureLight - light) * gathered, follow, dances: 1 - gathered)
            } else {
                if figured { light *= auraBright }
                if hosted > 0 {
                    let (spot, own, _) = hostSpot(i, p, t, lvl)
                    settle(i, to: body + (spot - body) * hosted, bright: light + (own - light) * hosted, follow, dances: 1 - hosted)
                } else { settle(i, to: body, bright: light, follow, dances: 1) }
            }
        }
    }

    // MARK: - Figur

    private static func smooth(_ x: Float) -> Float { let c = max(0, min(1, x)); return c * c * (3 - 2 * c) }
    /// Gemeinsamer Fortschritt, je Punkt um bis zu `spread` verzögert – ein Fließen statt eines Rucks.
    private static func stagger(_ x: Float, delay: Float, spread: Float) -> Float {
        smooth(x * (1 + spread) - delay * spread)
    }

    /// Bildschirm- in Schwarm-Koordinaten (Kameradrehung des Renderers rückwärts): Was hier flach liegt,
    /// zeigt immer genau zum Betrachter, egal wie sich die Kamera dreht.
    private var toWorld: (x: SIMD3<Float>, y: SIMD3<Float>, z: SIMD3<Float>) = (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1))

    private func stepFigure(dt: Float, cues: Cues) {
        let (yaw, pitch) = cameraAngles
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        toWorld = (SIMD3(cy, 0, -sy), SIMD3(-sp * sy, cp, -sp * cy), SIMD3(cp * sy, sp, cp * cy))

        if let next = cues.figure {
            // Zeiger wandern weiter, wenn die Uhr länger steht
            let minute = next == .clock ? Int(cues.now.timeIntervalSinceReferenceDate / 60) : 0
            if next != figure || minute != figureMinute || places.isEmpty { arrange(next, now: cues.now); figureMinute = minute }
        }
        workshop.calm = cues.calm
        if building { for p in cues.presses { workshop.press(p) }; workshop.step(dt) } else if !workshop.isEmpty { workshop.clear() }
        let goal: Float = cues.figure == nil ? 0 : 1
        let stride = dt / Self.gatherTime
        gather += max(-stride, min(stride, goal - gather))
        morph = min(1, morph + stride)
        if gather <= 0, goal == 0, figure != nil { figure = nil; places = []; placesFrom = [] }
    }

    /// Plätze der neuen Figur verteilen – einmal beim Wechsel, nicht pro Bild.
    private func arrange(_ next: SwarmFigure, now: Date) {
        // Nur der Wert hat sich geändert: Jeder Punkt behält seinen Platz in der Form und gleitet mit
        if case .form(let a) = figure, case .form(let b) = next, a.continues(b), places.count == particles.count, !formOrder.isEmpty {
            let spots = next.points(count: formOrder.count, now: now)
            for (k, i) in formOrder.enumerated() { places[i] = spots[k] }
            figure = next
            return
        }
        if case .work(let parts) = next {
            workshop.plan(parts)
            // Die Plätze rechnet die Werkstatt je Bild
            if !building || places.count != particles.count { places = [SwarmFigure.Point](repeating: .init(pos: .zero), count: particles.count) }
            placesFrom = places
            morph = 1
            figure = next
            return
        }
        let old = figure?.elapsed(at: now) ?? 0
        let hadPlaces = gather > 0 && places.count == particles.count
        // Aus der Werkstatt heraus: von dort, wo jeder Punkt gerade ist
        if hadPlaces, building { places = particles.map { .init(pos: SIMD2(simd_dot($0.pos, toWorld.x), simd_dot($0.pos, toWorld.y)), bright: $0.brightness) }; morph = 1 }
        // Jetziger Stand der alten Figur als Ausgangspunkt
        let before = hadPlaces ? particles.indices.map { blendedPlace($0, elapsed: old) } : []
        let members = particles.indices.filter { !Self.staysSphere($0) }
        let spots = next.points(count: members.count, now: now)
        let seen = members.map { SIMD2(simd_dot(particles[$0].pos, toWorld.x), simd_dot(particles[$0].pos, toWorld.y)) }
        let order = SwarmFigure.assign(seen, to: spots.map(\.pos))
        var fresh = [SwarmFigure.Point](repeating: .init(pos: .zero), count: particles.count)
        formOrder = [Int](repeating: 0, count: members.count)
        for (k, i) in members.enumerated() { fresh[i] = spots[order[k]]; formOrder[order[k]] = i }
        placesFrom = hadPlaces ? before : fresh
        places = fresh
        morph = hadPlaces ? 0 : 1
        figure = next
    }

    /// Platz eines Partikels samt Helligkeit; zwischen zwei Figuren überblendet.
    private func blendedPlace(_ i: Int, elapsed: Float) -> SwarmFigure.Point {
        let b = places[i]
        let light = b.arc >= 0 ? SwarmFigure.timerBrightness(arc: b.arc, elapsed: elapsed) : b.bright
        guard morph < 1 else { return .init(pos: b.pos, bright: light) }
        let a = placesFrom[i], m = Self.smooth(morph)
        return .init(pos: a.pos + (b.pos - a.pos) * m, bright: a.bright + (light - a.bright) * m)
    }

    /// Wo ein Punkt der Figur gerade ist: atmet minimal, hebt sich mit der Stimme und wellt sich leicht beim Sprechen.
    private func figureSpot(_ i: Int, _ p: Particle, _ t: Float, _ lvl: Float, _ elapsed: Float) -> (SIMD3<Float>, Float) {
        if building {
            let (v, b) = workshop.spot(i, seed: p.seed)
            let depth = 0.05 * sin(t * 0.7 + p.seed * 30)
            return (toWorld.x * (v.x * 1.05) + toWorld.y * (v.y * 1.05) + toWorld.z * depth, 0.95 * b * (1 + 0.35 * lvl) * (1 + glowBoost) * feel.bright)
        }
        let place = blendedPlace(i, elapsed: elapsed)
        let ripple = 1 + 0.035 * lvl * sin(simd_length(place.pos) * 8 - t * 6)
        // Die Form im Werk muss genau auf ihrer Linie liegen – sie atmet nicht mit
        var onEdge = false, size: Float = 1.05
        // Nur ihre Oberfläche ist in Bewegung
        if case .form = figure { onEdge = true; size = 1 }
        var v = place.pos * (onEdge ? size : 1.05 * ripple * bodyScaleFactor)
        if places[i].arc == SwarmForm.afloat { v.y += 0.03 * sin(v.x * 4.2 + t * 1.5) + 0.016 * sin(v.x * 7 - t * 2.1) }
        v.x += 0.007 * sin(t * 1.1 + p.seed * 40)
        v.y += 0.007 * sin(t * 0.9 + p.seed * 70) + (onEdge ? 0 : bodyY.x + laughOffset)
        let depth = 0.05 * sin(t * 0.7 + p.seed * 30)
        let light = 0.95 * place.bright * (1 + 0.35 * lvl) * (1 + glowBoost + laughShine) * feel.bright
        return (toWorld.x * v.x + toWorld.y * v.y + toWorld.z * depth, light)
    }

    // MARK: - Tafel

    private var host: Host?
    /// 0 = Kugel, 1 = Ring um die Tafel.
    private var hosting: Float = 0
    var hostAmount: Float { Self.smooth(hosting) }
    private var hostSpin: Float = 0
    /// Rand der Tafel in gleich langen Schritten, damit der Ring überall gleich dicht ist.
    private var rim: [SIMD2<Float>] = []
    private var rimFor = SIMD2<Float>(repeating: 0)
    /// Der Trupp, der schreibt: wie sehr er unterwegs ist und seine letzten Orte (neuester zuletzt).
    private var crew: Float = 0
    private var crewTrail: [SIMD2<Float>] = []

    private func stepHost(dt: Float, _ next: Host?, _ lvl: Float) {
        if let next {
            // Die Fläche gleitet mit, wenn sich das Fenster ändert
            let k = host == nil ? 1 : 1 - exp(-dt * 6)
            var h = host ?? next
            h.center += (next.center - h.center) * k; h.half += (next.half - h.half) * k; h.pen = next.pen
            host = h
        }
        let stride = dt / 1.5
        hosting += max(-stride, min(stride, (next == nil ? 0 : 1) - hosting))
        guard hosting > 0, let h = host else { host = nil; crew = 0; crewTrail = []; return }
        // Beim Persona-Wechsel jagt der Ring einmal um die Tafel, die Schrift bleibt ruhig
        hostSpin = (hostSpin + dt * (feel.speed * (0.012 + 0.02 * lvl) + (still ? 0 : 0.5 * turnGlow))).truncatingRemainder(dividingBy: 1)
        crew += ((next?.pen == nil ? 0 : 1) - crew) * (1 - exp(-dt * (next?.pen == nil ? 1.8 : 5)))
        if let p = next?.pen {
            crewTrail.append(p)
            if crewTrail.count > 26 { crewTrail.removeFirst() }
        } else if crew < 0.02 { crewTrail = [] }
        if rim.isEmpty || simd_distance(rimFor, h.half) > 0.01 {
            rimFor = h.half
            // Zwischen Ellipse und Rechteck: weich, lässt innen aber Platz für Zeilen
            let raw = (0...400).map { i -> SIMD2<Float> in
                let a = Float(i) / 400 * 2 * .pi, c = cos(a), s = sin(a)
                return SIMD2(copysign(pow(abs(c), 0.62), c) * h.half.x, copysign(pow(abs(s), 0.62), s) * h.half.y)
            }
            var length: [Float] = [0]
            for (a, b) in zip(raw, raw.dropFirst()) { length.append(length[length.count - 1] + simd_distance(a, b)) }
            var k = 0
            rim = (0..<256).map { i in
                let at = Float(i) / 256 * length[400]
                while k < 399, length[k + 1] < at { k += 1 }
                return raw[k] + (raw[k + 1] - raw[k]) * ((at - length[k]) / max(1e-5, length[k + 1] - length[k]))
            }
        }
    }

    /// Platz eines Punkts bei offener Tafel: im Ring, im schreibenden Trupp oder als matter Staub dahinter.
    private func hostSpot(_ i: Int, _ p: Particle, _ t: Float, _ lvl: Float) -> (SIMD3<Float>, Float, Bool) {
        guard let h = host, !rim.isEmpty else { return (p.rest, 0.3, false) }
        let mix = Float((Double(i) * 0.618_033_988_75).truncatingRemainder(dividingBy: 1))
        var v: SIMD2<Float>, light: Float, depth: Float
        if i % 9 == 4 {
            // Staub hinter der Schrift: hält das Innere lebendig, ohne beim Lesen zu stören
            v = SIMD2(p.home.x, p.home.y) * h.half * (0.86 + 0.04 * sin(t * 0.3 + p.seed * 40)) + SIMD2(sin(t * 0.23 + p.seed * 50), cos(t * 0.19 + p.seed * 70)) * 0.05
            light = 0.09; depth = -0.35
        } else {
            let u = mix + hostSpin * (0.5 + p.speed * 0.5) * (i % 7 == 0 ? -1.6 : 1), at = (u - u.rounded(.down)) * 256, k = Int(at) % 256
            v = rim[k] + (rim[(k + 1) % 256] - rim[k]) * (at - at.rounded(.down))
            // Der Ring atmet, wellt sich und schlägt mit der Stimme aus – nach außen, nie in die Schrift
            let a = mix * 2 * .pi, wave = 0.5 + 0.5 * sin(a * 3 + t * 0.7) * cos(a * 2 - t * 0.43), talk = lvl * (0.5 + 0.5 * sin(a * 11 - t * 6 + p.seed))
            let out = 0.02 + 0.19 * p.seed * p.seed + 0.09 * wave + 0.16 * talk + bodyScale.x * 0.5
            v += simd_normalize(v / simd_max(h.half * h.half, SIMD2(repeating: 0.01))) * out
            v.y += bodyY.x + laughOffset
            light = (0.5 + 0.22 * sin(t * 1.3 + p.seed * 30) + 0.75 * talk + 0.25 * wave) * (1 + glowBoost + laughShine)
            depth = 0.16 * sin(a * 2 + t * 0.5 + p.seed * 2)
        }
        v += h.center
        var quick = turning
        if i % 5 == 2, crew > 0.01, !crewTrail.isEmpty {
            // Trupp: zieht als kleiner Wirbel hinter der Schreibstelle her
            let lag = mix * mix, c = crewTrail[max(0, crewTrail.count - 1 - Int(lag * 24))], turn = p.seed * 2 * .pi + t * (2.2 + 2.4 * p.speed) * (i % 10 == 2 ? 1 : -1), r = 0.03 + 0.085 * p.seed
            v += (c + SIMD2(cos(turn), sin(turn * 1.13)) * r - v) * Self.smooth(crew)
            light += (0.95 - 0.55 * lag - light) * crew
            depth *= 1 - crew; quick = quick || crew > 0.5
        }
        // Die Tiefe soll nur leuchten, nicht verschieben: Verzerrung der Kamera vorab herausrechnen
        v *= (3 - depth) / 3
        return (toWorld.x * v.x + toWorld.y * v.y + toWorld.z * depth, light * feel.bright, quick)
    }

    // MARK: - Fortfliegen

    private func stepPresence(dt: Float, _ p: SwarmSignal.Presence) {
        if lastTrip != p.trip {
            // Eine neu geöffnete Ansicht holt vergangene Reisen nicht nach
            if lastTrip != nil, p.arriving {
                if awayAmount >= 0.98 { teleport(to: p.direction) } else if awayAmount < 0.02 { pendingArrival = p.direction }
            }
            if p.away { pendingArrival = nil }
            lastTrip = p.trip
        }
        if let from = pendingArrival {
            veil = max(0, veil - dt / 0.35)
            if veil <= 0 { teleport(to: from); pendingArrival = nil; veil = 1 }
            return
        }
        veil = min(1, veil + dt / 0.35)
        // Unterwegs die Richtung nicht wechseln – sonst springt der Strom
        if p.away, awayAmount < 0.02 { awayDirection = p.direction }
        let stride = dt / Self.travelTime
        awayAmount += max(-stride, min(stride, (p.away ? 1 : 0) - awayAmount))
    }

    /// Unsichtbar nach draußen setzen, um von dort hereinzukommen.
    private func teleport(to d: SIMD2<Float>) {
        awayDirection = d
        awayAmount = 1
        for i in particles.indices where !Self.staysBehind(i) {
            particles[i].rest = flown(i, particles[i].home).0
            particles[i].pos = particles[i].rest
        }
    }

    /// Ein paar matte Punkte bleiben zurück, damit die Fläche nicht tot wirkt.
    private static func staysBehind(_ i: Int) -> Bool { i % 40 == 20 }

    /// Position und Helligkeitsfaktor eines Punkts auf dem Weg nach draußen: Die Punkte am Rand ziehen zuerst los,
    /// der Rest folgt als schmaler werdender Strom.
    private func flown(_ i: Int, _ v: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        if Self.staysBehind(i) { return (v, 1 - 0.7 * Self.smooth(awayAmount)) }
        let p = particles[i]
        let dir = toWorld.x * awayDirection.x + toWorld.y * awayDirection.y
        let along = simd_dot(v, dir)
        let delay = max(0, min(1, (1.2 - along) / 2.4)) * 0.7 + p.seed * 0.3
        let e = Self.stagger(awayAmount, delay: delay, spread: 0.8)
        let edge = min(viewExtent.x / max(0.001, abs(awayDirection.x)), viewExtent.y / max(0.001, abs(awayDirection.y)))
        // Hinten liegende Punkte erscheinen perspektivisch näher an der Mitte → entsprechend weiter hinaus
        let distance = (min(20, edge) + 1.6) * 1.5
        let across = v - dir * along
        return (across * (1 - 0.5 * sin(e * .pi)) + dir * (along + distance * e), 1 - 0.4 * e)
    }

    /// Punkt an sein Ziel ziehen – letzter Schritt für Kugel und Figur.
    /// `dances`: wie sehr er mittanzt (Punkte einer Figur gar nicht, damit sie lesbar bleibt).
    private func settle(_ i: Int, to target: SIMD3<Float>, bright: Float, _ follow: Float, dances: Float) {
        var goal = target, light = bright
        if awayAmount > 0 {
            let (v, f) = flown(i, target)
            goal = v; light *= f
        }
        particles[i].rest += (goal - particles[i].rest) * follow
        let (p, shown) = dance.pose(i, rest: particles[i].rest, light: light, toWorld.x, toWorld.y, toWorld.z, share: dances * (1 - awayAmount))
        particles[i].pos = turning ? turned(p, i) : p
        particles[i].brightness = shown * (1 + 0.55 * turnGlow)
    }

    // MARK: - Persona-Wechsel

    private static let turnTime: Float = 2.6
    private var turnSeen = Date.distantPast
    private var turnAge: Float = .infinity
    /// Ohne Drehung, wenn „Bewegung reduzieren“ an ist – dann leuchtet er beim Farbwechsel nur auf.
    private var turning: Bool { turnAge < Self.turnTime && !still }
    private var still = false
    /// 0…1…0 über den Wirbel hinweg.
    private var turnGlow: Float { turnAge < Self.turnTime ? pow(sin(.pi * turnAge / Self.turnTime), 2) : 0 }

    private func stepTurn(dt: Float, _ at: Date) {
        if at > turnSeen {
            turnSeen = at
            // Nur frische Wechsel: Eine eben geöffnete Ansicht holt keinen alten nach. Mitten im Wirbel läuft der laufende zu Ende.
            if Date().timeIntervalSince(at) < 1, turnAge >= Self.turnTime {
                turnAge = 0
                #if os(macOS)
                still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                #else
                still = UIAccessibility.isReduceMotionEnabled
                #endif
            }
        }
        if turnAge < Self.turnTime { turnAge += dt }
    }

    /// Dreht ihn in sich um die senkrechte Achse: Die Mitte eilt voraus, außen zieht nach, und jeder dritte Punkt überholt die anderen. Jeder macht ganze Umdrehungen
    /// und kommt genau dort an, wo er ohnehin wäre – kein Sprung am Anfang oder Ende.
    private func turned(_ v: SIMD3<Float>, _ i: Int) -> SIMD3<Float> {
        let free = 1 - max(figureAmount, hostAmount)
        guard free > 0.001 else { return v }
        let x = simd_dot(v, toWorld.x), y = simd_dot(v, toWorld.y), z = simd_dot(v, toWorld.z)
        let far = min(1, simd_length(v) / 1.6), e = Self.stagger(turnAge / Self.turnTime, delay: 0.75 * far + 0.25 * particles[i].seed, spread: 0.45)
        let a = e * (i % 3 == 0 ? 4 : 2) * .pi, tight = 1 - 0.34 * turnGlow, c = cos(a) * tight, s = sin(a) * tight
        let w = toWorld.x * (x * c + z * s) + toWorld.y * (y * (1 + 0.16 * turnGlow)) + toWorld.z * (z * c - x * s)
        return v + (w - v) * free
    }

    // MARK: - Körpersprache

    /// Federn, Atem, Blick: alles, was der Schwarm als Ganzes „tut“.
    private func stepBody(dt: Float, mode: SwarmMode, cues: Cues) {
        // Moduswechsel: kleines Ausholen statt glattem Überblenden
        if mode != lastMode {
            switch mode {
            case .listening: bodyScale.v += 0.30; bodyY.v += 0.12          // zuwenden, „lehnt sich vor“
            case .thinking: bodyScale.v -= 0.22; thinkSide = Bool.random() ? 1 : -1
            case .speaking: bodyScale.v += 0.35                             // ausatmen ins Sprechen
            case .idle: bodyScale.v -= 0.12
            }
            lastMode = mode
            modeAge = 0
        }
        modeAge += dt
        for g in cues.gestures {
            switch g {
            case .inhale(let depth, let hold):
                breathDepth = max(0.25, min(1, depth)); breathHold = hold; breathAge = 0
            case .nod: bodyY.v -= 0.55
            case .aha: glow.v += 2.6; bodyScale.v += 0.25
            case .perk: bodyY.v += 0.35; bodyScale.v += 0.2; glow.v += 1.0
            case .laugh: laughAge = 0
            case .done: glow.v += 0.8
            case .failed: glow.v -= 0.9
            }
        }
        // Luft holen: in ~0,4 s einziehen, halten bis zum ersten Ton (der danach beginnt) oder bis die Zeit um ist, dann loslassen –
        // die Feder schwingt beim Loslassen von selbst etwas über (Ausatmen ins Sprechen).
        breathAge += dt
        let spokeSince = mode == .speaking && modeAge < breathAge
        let holding = breathAge < breathHold && !spokeSince
        let breathTarget: Float = breathAge < 0.4 && holding ? breathAge / 0.4 : (holding ? 1 : 0)
        breath += (breathTarget - breath) * (1 - exp(-dt * (breathTarget > breath ? 8 : 4)))

        let speakW = weight(.speaking)
        bodyScale.step(to: -0.035 * breathDepth * breath + (mode == .listening ? 0.015 : 0), dt: dt, omega: 7.5, zeta: 0.5)
        // Höhe folgt beim Sprechen der Satzmelodie – wie ein Kopf, der mit der Stimme mitgeht
        bodyY.step(to: speakW * max(-1, min(1, cues.pitch)) * 0.03, dt: dt, omega: 9, zeta: 0.42)
        // Betonung: kleiner Impuls nach außen, wenn eine betonte Silbe einsetzt
        if cues.stress > lastStress + 0.25 { bodyScale.v += 0.12 * cues.stress * speakW }
        lastStress = cues.stress
        glow.step(to: 0.18 * breath * breathDepth, dt: dt, omega: 6, zeta: 0.6)
        // Lachen: ein paar leichte, schnelle Hüpfer, die abklingen (direkt, nicht über die Feder – die wäre zu träge)
        if laughAge >= 0 {
            laughAge += dt
            if laughAge > 1.1 { laughAge = -1; laughOffset = 0; laughShine = 0 } else {
                let fade = 1 - laughAge / 1.1
                laughOffset = 0.026 * abs(sin(laughAge * .pi * 2 * 4.2)) * fade
                laughShine = 0.22 * fade
            }
        }

        // Blick: zuhören = zum Nutzer, nachdenken = zur Seite und leicht nach oben (wie Menschen beim Überlegen),
        // sprechen = zum Nutzer, Ruhe = schweift langsam umher. Kurz vor dem Antworten (Einatmen) schaut er zurück.
        let tm = Float(time.truncatingRemainder(dividingBy: 100_000))
        let faceDir = cues.face.map { SIMD3<Float>($0.x * 0.5, $0.y * 0.4, 1) }
        var target: SIMD3<Float>
        var focusTarget: Float
        switch mode {
        case .listening:
            target = faceDir ?? SIMD3(0, 0.04, 1); focusTarget = 1
        case .thinking:
            target = SIMD3(thinkSide * 0.8 + 0.1 * sin(tm * 0.7), 0.5 + 0.1 * sin(tm * 0.53), 0.35); focusTarget = 0.75
        case .speaking:
            target = faceDir ?? SIMD3(0.06 * sin(tm * 0.31), 0.03 * sin(tm * 0.43), 1); focusTarget = 0.85
        case .idle:
            target = SIMD3(0.45 * sin(tm * 0.071) + 0.2 * sin(tm * 0.23), 0.25 * sin(tm * 0.053 + 1), 1); focusTarget = 0.35 + 0.4 * abs(life.glance)
            target.x += 0.9 * life.glance
            // Gesang: wendet sich dem Nutzer zu, als sänge er mit
            if song > 0.01 {
                let toUser = faceDir ?? SIMD3(0.12 * sin(tm * 0.31), 0.05, 1)
                target += (toUser - target) * song
                focusTarget += 0.5 * song
            }
        }
        if breath > 0.3, mode != .speaking { target = faceDir ?? SIMD3(0, 0.03, 1); focusTarget = max(focusTarget, 0.9) }
        if let look = cues.look, mode != .thinking {
            target = SIMD3(look.x * 0.85, look.y * 0.85, 0.75); focusTarget = max(focusTarget, 0.8)
        }
        target = simd_normalize(target)
        let omega: Float = 8, zeta: Float = 0.85
        gazeVel += (omega * omega * (target - gaze) - 2 * zeta * omega * gazeVel) * dt
        gaze = simd_normalize(gaze + gazeVel * dt)
        focus.step(to: focusTarget, dt: dt, omega: 4, zeta: 0.9)
        // Bildschirm- in Schwarm-Koordinaten (Kameradrehung des Renderers rückwärts)
        let (yaw, pitch) = cameraAngles
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        let y = gaze.y * cp + gaze.z * sp
        let z1 = -gaze.y * sp + gaze.z * cp
        gazeWorld = SIMD3(gaze.x * cy + z1 * sy, y, -gaze.x * sy + z1 * cy)
    }

    private var modeAge: Float = 0
    private var breathHold: Float = 2.5
    private var laughOffset: Float = 0
    private var laughShine: Float = 0

    /// Körper auf einen Punkt anwenden: Vorderseite in Blickrichtung (vorgewölbt, dichter, heller), Größe, Höhe.
    /// Liefert die Position und einen Helligkeitsfaktor.
    private func applyBody(_ v: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        let len = max(0.001, simd_length(v))
        let dir = v / len
        let f = max(0, focus.x)
        let a = simd_dot(dir, gazeWorld)
        let cx = max(0, min(1, (a - 0.45) / 0.55))
        let cap: Float = cx * cx * (3 - 2 * cx)
        var out = v
        if f > 0.01, cap > 0 {
            out = simd_normalize(dir + gazeWorld * (0.18 * f * cap)) * len * (1 + 0.05 * f * cap * cap)
        }
        out *= bodyScaleFactor
        out.y += bodyY.x + laughOffset
        return (out, (1 + 0.5 * f * cap * cap) * (1 + glowBoost + laughShine))
    }

    // MARK: - Emotion

    /// Globaler Rhythmus: sanftes Wogen, Herzschlag (doppelter Schlag) oder fröhliches Hüpfen.
    private func emotionPulse() -> Float {
        let ph = beatPhase * 2 * .pi
        let wave = sin(ph) * feel.waveAmp
        let beat = (pow(max(0, sin(ph)), 12) + 0.6 * pow(max(0, sin(ph - 0.9)), 12)) * feel.beatAmp
        let hop = abs(sin(ph)) * feel.hopAmp
        return wave + beat + hop + burst * 0.16
    }

    private func applyFeel(_ target: SIMD3<Float>, _ p: Particle, _ t: Float, _ pulse: Float) -> SIMD3<Float> {
        // Streuung: jede Partikel-Schale weiter nach außen/innen schieben
        let spread = 1 + (p.shell - 1) * (feel.spread - 1) * 1.5
        var v = target * (feel.scale * spread * (1 + pulse))
        // Heben/Hängen: Traurigkeit lässt die Wolke nach unten durchhängen, Freude hebt sie leicht
        let len = max(0.001, simd_length(target))
        v.y += feel.lift * (1.1 - 0.4 * target.y / len)
        // feines Zittern (besorgt) – je Partikel eigene Phase
        if feel.jitter > 0.0005 {
            v += SIMD3(sin(t * 31 + p.seed * 97), sin(t * 27 + p.seed * 61), sin(t * 35 + p.seed * 43)) * feel.jitter
        }
        return v
    }

    // MARK: - Musik

    /// Song-Visualizer nach Stimmung – nur Bewegung, Helligkeit bleibt gleich:
    /// entspannt = langsam und weich, elegant = gegenläufig gleitende Bänder,
    /// schnell/wild = ungeordnetes Durcheinanderwirbeln, melancholisch = langsam und leicht hängend.
    private func applyMusic(_ target: SIMD3<Float>, _ p: Particle, _ w: Float) -> SIMD3<Float> {
        let m = motion
        // Gleitende Bänder: Drehung um die Achse, Winkel je nach Breitengrad unterschiedlich und gegenläufig.
        // Drehung ändert den Abstand zur Mitte nicht → die Kugel bleibt Kugel.
        var v = abs(swirlPhase) > 0.0001
            ? rotate(target, axis: mood.axis, angle: swirlPhase * cos(p.home.y * 4.2)) : target
        guard w > 0.005 else { return v }
        let len = max(0.001, simd_length(v))
        let dir = v / len
        // Streuung
        v *= 1 + (p.shell - 1) * (m.spread - 1) * 1.5 * w
        // Weiches Wogen über die Oberfläche
        let lat = simd_dot(dir, mood.axis)
        v *= 1 + m.sway * (1 - 0.6 * rest) * w * sin(lat * 3 + swayPhase + p.seed * 0.4)
        // Break: etwas lockerer, schwebt langsam
        if rest > 0.01 { v *= 1 + rest * w * ((p.shell - 1) * 0.35 + 0.02 * sin(Float(time.truncatingRemainder(dividingBy: 1000)) * 0.9 + p.seed * 6)) }
        // Durcheinanderwirbeln (schnelle Songs)
        if m.chaos > 0.002 {
            let q = p.home * 2.3 + SIMD3(repeating: musicTime + p.seed * 9)
            let n = SIMD3(noise(q), noise(q + SIMD3(5.2, 1.3, 7.7)), noise(q + SIMD3(2.9, 8.1, 3.4)))
            v += n * (m.chaos * w * len * (1 - 0.8 * rest))
        }
        // Schweben und Heben/Senken
        v.y += (m.bob * (1 - 0.5 * rest) * sin(swayPhase * 1.3 + p.home.y * 1.5) + m.lift) * w
        return v
    }

    // MARK: - Tanz zum echten Ton

    /// Break (0…1), Gesang (0…1), Leuchten nach dem Drop (1 → 0) – weich überblendet.
    private var rest: Float = 0, song: Float = 0, dropGlow: Float = 0
    /// Wie sehr gerade nach echtem Ton getanzt wird (0…1).
    private var dancing: Float = 0
    /// Gestalten, Sammeln und Explodieren (siehe `DanceShow`).
    private(set) var dance: DanceShow
    /// Verschiebung des tanzenden Körpers (für den Lichtkern).
    var danceShift: SIMD2<Float> { dance.shift * dance.visible }

    private func stepDance(dt: Float, _ d: DanceFrame?, _ w: Float, _ options: DanceShow.Options) {
        rest += ((d?.resting == true ? 1 : 0) - rest) * (1 - exp(-dt * (d?.resting == true ? 1.8 : 6)))
        song += ((d.map { $0.vocals > 0.25 ? min(1, $0.vocals * 1.5) : 0 } ?? 0) - song) * (1 - exp(-dt * 1.8))
        dancing += ((d == nil ? 0 : 1) - dancing) * (1 - exp(-dt * 2))
        dropGlow = d?.dropAge.map { exp(-$0 * 1.6) * (d?.dropSize ?? 1) } ?? 0
        dance.step(dt: dt, d, weight: w, options: options)
    }

    /// Zielstil: Klang des Songs, dazu seine Stimmung laut Titel, falls bekannt.
    private func style(_ music: MoodMix?, _ d: DanceFrame?) -> MusicMood.Motion {
        var m = music?.motion ?? MusicMood.Motion()
        if let d { m.approach(d.character.motion(bpm: d.bpm), d.character.known * (d.titled ? 0.5 : 1)) }
        return m
    }

    // MARK: - Modus-Felder

    /// Weiche, großflächige Formabweichung: die Kugel wölbt sich langsam mal hier, mal dort.
    /// Niedrige Frequenz → die Form bleibt als Ganzes erkennbar, nur nicht perfekt.
    private func shape(_ dir: SIMD3<Float>, _ t: Float) -> Float {
        let q = dir * 1.1 + mood.deformOffset + SIMD3(t * 0.07, -t * 0.05, t * 0.06)
        return 1 + mood.deform * noise(q)
    }

    /// Ruhe: große, locker gestreute, rotierende Kugel. Lebendig durch Wandern der Punkte
    /// entlang der Oberfläche – der Radius bleibt praktisch konstant, nichts zieht sich zusammen.
    private func idle(_ p: Particle, _ t: Float) -> (SIMD3<Float>, Float) {
        var dir = rotate(p.home, axis: mood.axis, angle: idleSpin * p.speed)
        let q = dir * 1.3
        let wander = SIMD3(noise(q + SIMD3(t * 0.11, p.seed * 7, 0)),
                           noise(q + SIMD3(0, t * 0.13, p.seed * 5)),
                           noise(q + SIMD3(p.seed * 3, 0, t * 0.12)))
        dir = simd_normalize(dir + wander * 0.14)
        let shell = 1 + (p.shell - 1) * 1.6                       // ca. 0.71…1.29 → gestreut
        let wobble = 0.012 * sin(t * 0.9 + p.seed * 40)            // je Partikel eigene Phase; das Atmen des Ganzen kommt von `life`
        let r = 1.04 * shell * (1 + 0.3 * (shape(dir, t) - 1)) + wobble
        let b = 0.55 + 0.25 * sin(t * 1.3 + p.seed * 30)
        return (dir * r, b)
    }

    private func listening(_ p: Particle, _ t: Float, _ lvl: Float) -> (SIMD3<Float>, Float) {
        let dir = rotate(p.home, axis: SIMD3(0, 1, 0), angle: t * 0.05)
        let ripple = sin(dir.y * 7 - t * 4.5 + p.seed) * 0.05 * (0.4 + lvl * 2.5)
        let r = 0.92 * (0.85 + p.shell * 0.15) * shape(dir, t) + ripple + lvl * 0.18
        return (dir * r, 0.7 + lvl * 0.6)
    }

    /// Nachdenken: Die Punkte sammeln sich in zwei Armen, die sich um die Kugel wickeln – je länger er überlegt, desto enger.
    private func musing(_ p: Particle, _ t: Float) -> (SIMD3<Float>, Float) {
        let tight = life.tense
        let phi = atan2(p.home.z, p.home.x), arm = 2 * phi - (1.5 + 4.5 * tight) * p.home.y - thinkPhase * 0.8 + (p.seed - 0.5) * 0.35
        let gathered = rotate(p.home, axis: SIMD3(0, 1, 0), angle: (0.2 + 0.26 * tight) * sin(arm))
        // Dreht sich wie beim Sprechen: So muss beim ersten Wort kaum ein Punkt den Platz wechseln
        let dir = rotate(gathered, axis: mood.axis, angle: speakSpin), ridge = cos(arm)
        let r = 0.92 * (1 + (p.shell - 1) * 0.9) * (1 + 0.5 * (shape(dir, t) - 1)) * (1 + 0.10 * tight * ridge)
        return (dir * r, 0.78 + 0.35 * tight * ridge + 0.12 * sin(t * 1.6 + p.seed * 40))
    }

    /// Nachdenken bei Lebendigkeit „Ruhig“: kreisende Ringe.
    private func thinking(_ p: Particle, _ t: Float) -> (SIMD3<Float>, Float) {
        let k = Float(p.ring)
        // Jeder Ring hat eine eigene, präzedierende Achse
        let base = rotate(SIMD3<Float>(sin(k * 1.9) * mood.ringTilt, 1, cos(k * 2.7) * mood.ringTilt),
                          axis: mood.axis, angle: t * (0.25 + 0.08 * k))
        let axis = simd_normalize(base)
        let u = simd_normalize(simd_cross(axis, SIMD3(0.31, 0.12, 0.94)))
        let v = simd_cross(axis, u)
        let dirSign: Float = p.ring % 2 == 0 ? 1 : -1
        let angle = p.seed * .pi * 2 + thinkPhase * (1.3 + 0.35 * k) * dirSign * p.speed
        let ringDir = u * cos(angle) + v * sin(angle)
        // Ringe leicht unrund und atmend statt perfekte Kreise
        let radius = (0.55 + 0.15 * k + 0.04 * sin(angle * mood.lobes + t * 2)) * shape(ringDir, t)
        // Ringe als dicke Bänder statt dünner Linien – bleiben auch von der Seite gesehen voluminös
        let thickness = (p.speed - 1) * 0.35 + sin(angle * mood.lobes + t * 2.4 + k) * 0.08
        let pos = ringDir * (radius + (p.shell - 1) * 0.3) + axis * thickness
        // Ruhiges Glimmen statt schnellem Flackern – konzentriert, nicht hektisch
        let flicker = 0.7 + 0.3 * sin(t * 3.5 + p.seed * 40)
        return (pos, 0.6 + 0.5 * flicker)
    }

    private func speaking(_ p: Particle, _ t: Float, _ lvl: Float) -> (SIMD3<Float>, Float) {
        let dir = rotate(p.home, axis: mood.axis, angle: speakSpin)
        let lat = simd_dot(dir, mood.axis)
        let wave = sin(lat * mood.lobes * 2.2 - t * 7 + p.seed * 0.5)
        let n = noise(dir * 2.1 + SIMD3(repeating: t * 0.4))
        let r = p.shell * (0.98 + lvl * 0.2) * shape(dir, t) + wave * 0.06 * (0.35 + lvl * 1.4) + n * 0.04
        return (dir * r, 0.75 + lvl * 0.7 + 0.15 * wave)
    }

    // MARK: - Mathe

    private func rotate(_ v: SIMD3<Float>, axis a: SIMD3<Float>, angle: Float) -> SIMD3<Float> {
        let c = cos(angle), s = sin(angle)
        return v * c + simd_cross(a, v) * s + a * simd_dot(a, v) * (1 - c)
    }

    private func noise(_ p: SIMD3<Float>) -> Float {
        let a = sin(p.x * 1.7 + sin(p.y * 2.1)) * cos(p.y * 1.3 + sin(p.z * 1.9))
        let b = sin(p.z * 2.3 + cos(p.x * 1.1)) * cos(p.x * 0.9 - p.z * 0.6)
        return (a + b) * 0.5
    }
}
