import Foundation
import simd

/// Wetterlagen, die der Schwarm als Zeichen zeigen kann.
enum SwarmWeather: String, CaseIterable, Sendable {
    case sun, cloud, rain, snow, storm, fog
}

/// Zeichen, zu denen sich der Schwarm kurz ordnet: Er zeigt, worum es geht, statt es nur zu sagen.
/// Koordinaten der Figuren: x nach rechts, y nach oben, etwa −1…1, dem Betrachter zugewandt.
enum SwarmFigure: Equatable, Sendable {
    /// Ring, der mit der Restzeit leerläuft.
    case timer(end: Date, total: TimeInterval)
    /// Zifferblatt mit der aktuellen Uhrzeit.
    case clock
    case weather(SwarmWeather)
    /// Wegverlauf vom Start zum Ziel. Ohne brauchbare Punkte: ein stilisierter Weg.
    case route([SIMD2<Float>])
    case envelope, calendar, trash, check, question
    /// Umrisse der Teile eines Werks, aus denen gleich etwas zum Anfassen wird.
    case outline([Part])
    /// Form, die der Schwarm im offenen Werk trägt.
    case form(SwarmForm)

    /// `box`: Mitte, Breite, Höhe. `round`: Kreis bzw. ganz runde Enden.
    /// `laid`: Die Kante steht sofort, statt erst von den Trupps gezogen zu werden (`SwarmWorkshop`).
    struct Part: Equatable, Sendable { var box: SIMD4<Float>; var round = false; var laid = false }

    /// Verstrichener Anteil des Timers (0 = gerade gestellt, 1 = abgelaufen); nil bei allen anderen Figuren.
    func elapsed(at now: Date) -> Float? {
        guard case .timer(let end, let total) = self else { return nil }
        guard total.isFinite, total > 0 else { return 1 }
        let left = end.timeIntervalSince(now) / total
        guard left.isFinite else { return 1 }
        return Float(1 - max(0, min(1, left)))
    }
}

// MARK: - Punkte

extension SwarmFigure {
    /// Ein Platz in der Figur.
    struct Point: Equatable, Sendable {
        var pos: SIMD2<Float>
        /// Helligkeit relativ zur normalen Linie.
        var bright: Float = 1
        /// Nur beim Timer: Lage auf dem Ring (0…1, im Uhrzeigersinn ab oben), sonst −1.
        var arc: Float = -1
    }

    /// Linienzug mit eigener Dichte (mehr Punkte je Länge) – kleine Details brauchen mehr, um lesbar zu bleiben.
    private struct Stroke {
        var path: [SIMD2<Float>]
        var density: Float = 1
        var bright: Float = 1
    }

    /// Genau `count` Punkte, gleichmäßig über alle Linien verteilt. Rein rechnerisch und bei gleicher Eingabe
    /// immer gleich; wird nur beim Wechsel der Figur gerufen, nicht pro Bild.
    func points(count: Int, now: Date = Date()) -> [Point] {
        guard count > 0 else { return [] }
        if case .timer = self {
            return (0..<count).map { i in
                let arc = (Float(i) + 0.5) / Float(count)
                let a = arc * 2 * .pi
                // Zwei leicht gegeneinander versetzte Bahnen: ein Band statt einer harten Linie
                let r: Float = 0.9 + Self.lane(i) * 0.07
                return Point(pos: SIMD2(sin(a) * r, cos(a) * r), arc: arc)
            }
        }
        if case .form(let f) = self { return f.points(count: count) }
        return Self.sample(strokes(now: now), count: count)
    }

    /// Helligkeit eines Timer-Punkts: Restzeit leuchtet, der verstrichene Teil bleibt als schwache Spur stehen,
    /// die Kante dazwischen ist am hellsten.
    static func timerBrightness(arc: Float, elapsed: Float) -> Float {
        let x = max(0, min(1, (arc - elapsed) / 0.012 + 0.5))
        let lit = x * x * (3 - 2 * x)
        let edge = elapsed < 0.999 ? max(0, 1 - abs(arc - elapsed - 0.008) / 0.016) : 0
        return 0.1 + 0.9 * lit + 0.6 * edge * lit
    }

    /// Seitlicher Versatz −0,5…0,5, gut gemischt (goldener Schnitt) statt zufällig.
    private static func lane(_ i: Int) -> Float {
        let v = Double(i) * 0.618_033_988_75
        return Float(v - v.rounded(.down)) - 0.5
    }

    private static func sample(_ strokes: [Stroke], count: Int) -> [Point] {
        struct Segment { let a, b: SIMD2<Float>; let start, weight, bright: Float }
        var segments: [Segment] = []
        var total: Float = 0, plain: Float = 0
        for s in strokes {
            for (a, b) in zip(s.path, s.path.dropFirst()) {
                let len = simd_distance(a, b)
                guard len.isFinite, len > 1e-5 else { continue }
                segments.append(Segment(a: a, b: b, start: total, weight: len * s.density, bright: s.bright))
                total += len * s.density
                plain += len
            }
        }
        guard let last = segments.last, total > 0 else {
            return [Point](repeating: Point(pos: .zero), count: count)
        }
        // Viele Punkte auf kurzer Strecke → breiterer Strich statt gleißender Linie
        let width = max(0.012, min(0.085, Float(count) * 0.0011 / plain))
        var out: [Point] = []
        out.reserveCapacity(count)
        var k = 0
        for i in 0..<count {
            let at = (Float(i) + 0.5) / Float(count) * total
            while k < segments.count - 1, at >= segments[k].start + segments[k].weight { k += 1 }
            let s = k < segments.count ? segments[k] : last
            let f = max(0, min(1, (at - s.start) / s.weight))
            let d = simd_normalize(s.b - s.a)
            let side = SIMD2(-d.y, d.x) * (lane(i) * width)
            out.append(Point(pos: s.a + (s.b - s.a) * f + side, bright: s.bright))
        }
        return out
    }

    // MARK: Linien

    private static func arc(_ c: SIMD2<Float>, _ r: Float, from: Float, to: Float, steps: Int = 48) -> [SIMD2<Float>] {
        (0...steps).map { i in
            let a = (from + (to - from) * Float(i) / Float(steps)) * .pi / 180
            return c + SIMD2(cos(a), sin(a)) * r
        }
    }
    private static func box(_ b: SIMD4<Float>, corner: Float) -> [SIMD2<Float>] {
        let w = b.z / 2, h = b.w / 2, r = min(corner, w, h), c = SIMD2(b.x, b.y)
        let round = arc(c + SIMD2(w - r, h - r), r, from: 90, to: 0, steps: 6) + arc(c + SIMD2(w - r, r - h), r, from: 0, to: -90, steps: 6)
            + arc(c + SIMD2(r - w, r - h), r, from: -90, to: -180, steps: 6) + arc(c + SIMD2(r - w, h - r), r, from: 180, to: 90, steps: 6)
        return round + [round[0]]
    }
    private static func circle(_ c: SIMD2<Float>, _ r: Float) -> [SIMD2<Float>] { arc(c, r, from: 90, to: -270) }
    /// Kleiner gefüllt wirkender Punkt.
    private static func dot(_ c: SIMD2<Float>, _ r: Float = 0.045) -> Stroke {
        Stroke(path: arc(c, r, from: 0, to: 360, steps: 10), density: 1.3, bright: 1.1)
    }

    /// Umriss einer Wolke: drei Bögen über einer geraden Unterkante. `lift` verschiebt sie nach oben, `s` skaliert.
    private static func cloud(lift: Float = 0, scale s: Float = 1) -> [SIMD2<Float>] {
        let l = SIMD2<Float>(-0.58, -0.12), m = SIMD2<Float>(-0.08, 0.16), r = SIMD2<Float>(0.52, -0.05)
        let rl: Float = 0.33, rm: Float = 0.5, rr: Float = 0.4
        func outside(_ p: SIMD2<Float>, _ c: SIMD2<Float>, _ radius: Float) -> Bool { simd_distance(p, c) >= radius }
        var path = Array(arc(l, rl, from: 270, to: 0, steps: 90).prefix { outside($0, m, rm) })
        path += arc(m, rm, from: 225, to: -45, steps: 90).filter { outside($0, l, rl) && outside($0, r, rr) }
        path += arc(r, rr, from: 180, to: -90, steps: 90).filter { outside($0, m, rm) }
        path.append(path[0])
        return path.map { $0 * s + SIMD2(0, lift) }
    }

    private func strokes(now: Date) -> [Stroke] {
        switch self {
        case .timer, .form: return []
        case .clock:
            let c = Calendar.current.dateComponents([.hour, .minute], from: now)
            let minute = Float(c.minute ?? 0)
            let hour = Float((c.hour ?? 0) % 12) + minute / 60
            func hand(_ turns: Float, _ len: Float) -> [SIMD2<Float>] {
                let a = turns * 2 * .pi
                return [.zero, SIMD2(sin(a), cos(a)) * len]
            }
            var s = [Stroke(path: Self.circle(.zero, 0.92)),
                     Stroke(path: hand(hour / 12, 0.42), density: 1.7, bright: 1.25),
                     Stroke(path: hand(minute / 60, 0.68), density: 1.3, bright: 1.1)]
            for i in 0..<12 {
                let a = Float(i) / 12 * 2 * .pi
                let d = SIMD2(sin(a), cos(a))
                s.append(Stroke(path: [d * (i % 3 == 0 ? 0.72 : 0.78), d * 0.83], bright: 0.8))
            }
            return s
        case .weather(let w): return Self.weather(w)
        case .outline(let boxes):
            return boxes.map { Stroke(path: Self.box($0.box, corner: $0.round ? 9 : 0.06), density: $0.round ? 1.3 : 0.8, bright: $0.round ? 0.95 : 0.65) }
        case .route(let raw):
            let p = Self.routePath(raw)
            // Start: kleiner Punkt. Ziel: Ring um den Endpunkt.
            return [Stroke(path: p), Self.dot(p[0], 0.05),
                    Stroke(path: Self.circle(p[p.count - 1], 0.13), density: 1.2, bright: 1.15), Self.dot(p[p.count - 1])]
        case .envelope:
            return [Stroke(path: [SIMD2(-0.92, 0.6), SIMD2(0.92, 0.6), SIMD2(0.92, -0.6), SIMD2(-0.92, -0.6), SIMD2(-0.92, 0.6)]),
                    Stroke(path: [SIMD2(-0.92, 0.6), SIMD2(0, -0.1), SIMD2(0.92, 0.6)])]
        case .calendar:
            var s = [Stroke(path: [SIMD2(-0.8, 0.68), SIMD2(0.8, 0.68), SIMD2(0.8, -0.82), SIMD2(-0.8, -0.82), SIMD2(-0.8, 0.68)]),
                     Stroke(path: [SIMD2(-0.8, 0.32), SIMD2(0.8, 0.32)]),
                     Stroke(path: [SIMD2(-0.42, 0.88), SIMD2(-0.42, 0.52)], density: 1.3),
                     Stroke(path: [SIMD2(0.42, 0.88), SIMD2(0.42, 0.52)], density: 1.3)]
            for row in 0..<3 {
                for col in 0..<4 { s.append(Self.dot(SIMD2(-0.48 + 0.32 * Float(col), 0.04 - 0.29 * Float(row)), 0.04)) }
            }
            return s
        case .trash:
            return [Stroke(path: [SIMD2(-0.72, 0.52), SIMD2(0.72, 0.52)]),
                    Stroke(path: [SIMD2(-0.24, 0.52), SIMD2(-0.2, 0.76), SIMD2(0.2, 0.76), SIMD2(0.24, 0.52)]),
                    Stroke(path: [SIMD2(-0.58, 0.52), SIMD2(-0.46, -0.86), SIMD2(0.46, -0.86), SIMD2(0.58, 0.52)]),
                    Stroke(path: [SIMD2(-0.23, 0.26), SIMD2(-0.18, -0.6)], bright: 0.75),
                    Stroke(path: [SIMD2(0, 0.26), SIMD2(0, -0.6)], bright: 0.75),
                    Stroke(path: [SIMD2(0.23, 0.26), SIMD2(0.18, -0.6)], bright: 0.75)]
        case .check:
            return [Stroke(path: [SIMD2(-0.72, 0.0), SIMD2(-0.2, -0.56), SIMD2(0.76, 0.58)])]
        case .question:
            var hook = Self.arc(SIMD2(0, 0.42), 0.42, from: 170, to: -50)
            hook += [SIMD2(0.06, -0.12), SIMD2(0, -0.28), SIMD2(0, -0.42)]
            return [Stroke(path: hook), Stroke(path: Self.arc(SIMD2(0, -0.76), 0.06, from: 0, to: 360, steps: 12), density: 1.4)]
        }
    }

    private static func weather(_ w: SwarmWeather) -> [Stroke] {
        switch w {
        case .sun:
            return [Stroke(path: circle(.zero, 0.44))] + (0..<8).map { i in
                let a = Float(i) / 8 * 2 * .pi
                let d = SIMD2(sin(a), cos(a))
                return Stroke(path: [d * 0.64, d * 0.94])
            }
        case .cloud:
            return [Stroke(path: cloud(lift: -0.04))]
        case .rain:
            let drops: [SIMD2<Float>] = [SIMD2(-0.5, -0.36), SIMD2(0, -0.36), SIMD2(0.5, -0.36), SIMD2(-0.27, -0.66), SIMD2(0.23, -0.66)]
            return [Stroke(path: cloud(lift: 0.32, scale: 0.92))]
                + drops.map { Stroke(path: [$0, $0 + SIMD2(-0.09, -0.24)], density: 1.3) }
        case .snow:
            let flakes: [SIMD2<Float>] = [SIMD2(-0.52, -0.46), SIMD2(0.02, -0.5), SIMD2(0.54, -0.46), SIMD2(-0.26, -0.82), SIMD2(0.29, -0.82)]
            return [Stroke(path: cloud(lift: 0.32, scale: 0.92))] + flakes.flatMap { c in
                (0..<3).map { k in
                    let a = Float(k) * .pi / 3 + .pi / 2
                    let d = SIMD2(cos(a), sin(a)) * 0.11
                    return Stroke(path: [c - d, c + d], density: 1.2)
                }
            }
        case .storm:
            return [Stroke(path: cloud(lift: 0.32, scale: 0.92)),
                    Stroke(path: [SIMD2(0.12, -0.2), SIMD2(-0.17, -0.55), SIMD2(0.08, -0.55), SIMD2(-0.12, -0.96)], density: 1.6, bright: 1.25)]
        case .fog:
            return [Stroke(path: cloud(lift: 0.34, scale: 0.85))] + (0..<3).map { row in
                let y = -0.3 - 0.27 * Float(row), half: Float = row == 1 ? 0.88 : 0.66
                return Stroke(path: (0...40).map { i in
                    let x = -half + 2 * half * Float(i) / 40
                    return SIMD2(x, y + 0.045 * sin(x * 7 + Float(row) * 1.6))
                })
            }
        }
    }

    /// Wegpunkte aufräumen: Unbrauchbares weglassen und – falls nötig – ohne Verzerrung ins Bild einpassen.
    static func routePath(_ raw: [SIMD2<Float>]) -> [SIMD2<Float>] {
        var p: [SIMD2<Float>] = []
        // Mehr als ein paar hundert Stützstellen sieht niemand
        let step = max(1, raw.count / 400)
        for (i, v) in raw.enumerated() where i % step == 0 || i == raw.count - 1 {
            guard v.x.isFinite, v.y.isFinite, abs(v.x) < 1e6, abs(v.y) < 1e6 else { continue }
            if let l = p.last, simd_distance(l, v) < 1e-5 { continue }
            p.append(v)
        }
        guard p.count >= 2 else {
            return (0...60).map { i in
                let x = Float(i) / 60
                return SIMD2(-0.78 + 1.56 * x, -0.55 + 1.1 * x + 0.34 * sin(x * 2 * .pi))
            }
        }
        var lo = p[0], hi = p[0]
        for v in p { lo = simd_min(lo, v); hi = simd_max(hi, v) }
        let limit: Float = 0.85   // Platz für den Zielring
        if simd_reduce_min(lo) < -limit || simd_reduce_max(hi) > limit {
            let mid = (lo + hi) / 2, k = 2 * limit / max(1e-5, simd_reduce_max(hi - lo))
            p = p.map { ($0 - mid) * k }
        }
        return p
    }

    // MARK: Zuordnung

    /// Welcher Schwarmpunkt welchen Platz bekommt (`result[i]` = Platz für Punkt i): beide Mengen in senkrechte
    /// Streifen teilen und darin nach Höhe ordnen. So bleiben Nachbarn Nachbarn, statt kreuz und quer zu fliegen.
    static func assign(_ from: [SIMD2<Float>], to: [SIMD2<Float>]) -> [Int] {
        let n = min(from.count, to.count)
        guard n > 0 else { return [] }
        let size = max(1, Int(Double(n).squareRoot().rounded(.up)))
        func order(_ v: [SIMD2<Float>]) -> [Int] {
            let byX = (0..<n).sorted { v[$0].x < v[$1].x }
            return stride(from: 0, to: n, by: size).flatMap { s in
                byX[s..<min(n, s + size)].sorted { v[$0].y < v[$1].y }
            }
        }
        var out = [Int](repeating: 0, count: n)
        for (a, b) in zip(order(from), order(to)) { out[a] = b }
        return out
    }
}

// MARK: - Werkzeug-Ergebnisse

extension SwarmFigure {
    /// Passende Figur zu einem erfolgreichen Werkzeug-Ergebnis (Formate siehe `ToolBox.perform`). nil = keine –
    /// lieber nichts zeigen als etwas, das nicht stimmt. `output` wird nur gelesen, nie als Anweisung verstanden.
    static func figure(forTool name: String, output: String) -> SwarmFigure? {
        figure(forTool: name, output: output, now: Date())
    }

    static func figure(forTool name: String, output: String, now: Date) -> SwarmFigure? {
        switch name {
        case "get_weather":
            // Regulärer Ausdruck statt JSON: ToolBox.run hängt dem Ergebnis manchmal noch einen Hinweis an
            guard let m = output.range(of: #""conditionNow"\s*:\s*"[^"]*""#, options: .regularExpression) else { return nil }
            let condition = output[m].split(separator: "\"").last.map(String.init) ?? ""
            guard let w = weather(condition) else { return nil }
            // Klarer Nachthimmel ist keine Sonne
            if w == .sun, !isDaylight(now) { return nil }
            return .weather(w)
        case "get_calendar_events":
            return output.hasPrefix("[") || output.hasPrefix("Keine Termine") ? .calendar : nil
        case "create_calendar_event":
            if output.hasPrefix("Termin angelegt") { return .calendar }
            return output.hasPrefix("Rückfrage nötig") ? .question : nil
        case "create_reminder":
            return output.hasPrefix("Angelegt:") || output.hasPrefix("Gab es gerade schon") ? .check : nil
        case "edit_reminder":
            if output.hasPrefix("Gelöscht:") { return .trash }
            return output.hasPrefix("Abgehakt:") || output.hasPrefix("Geändert:") ? .check : nil
        case "forget_fact":
            return output.hasPrefix("Vergessen:") ? .trash : nil
        case "send_message":
            // Nur wenn wirklich gesendet – ein vorbereiteter Text ist noch keine Nachricht
            return output.hasPrefix("Gesendet an ") ? .envelope : nil
        case "manage_alarms":
            // Direktbefehl „Stell einen Wecker“ bestätigt mit „Okay, …“; Timer („… gestellt: in 8 Minuten“) zeigen ihren Ring selbst
            if output.hasPrefix("Okay, Wecker gestellt: "), !output.hasPrefix("Okay, Wecker gestellt: in ") { return .clock }
            if output.hasPrefix("Wecker gestellt") || output.hasPrefix("Wecker geändert") { return .clock }
            return output.hasPrefix("Wecker ") && output.hasSuffix("gelöscht.") ? .trash : nil
        case "get_travel_time":
            return output.hasPrefix("Ca. ") ? .route([]) : nil
        case "navigate":
            return output.hasPrefix("Navigation in ") || output.hasPrefix("Google-Maps-Route geöffnet") ? .route([]) : nil
        default: return nil
        }
    }

    /// Klartext aus `WeatherService.describe` → Zeichen.
    static func weather(_ condition: String) -> SwarmWeather? {
        let c = condition.lowercased()
        if c.contains("gewitter") { return .storm }
        if c.contains("schnee") { return .snow }
        if c.contains("regen") { return .rain }
        if c.contains("nebel") { return .fog }
        if c.contains("bewölkt") || c.contains("bedeckt") { return .cloud }
        return c == "klar" || c == "sonnig" ? .sun : nil
    }

    /// Grob: Ist es gerade hell? (Tageslänge für Mitteleuropa – genauer muss es für ein Symbol nicht sein.)
    static func isDaylight(_ now: Date, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let hour = Double(c.hour ?? 12) + Double(c.minute ?? 0) / 60
        let day = Double(calendar.ordinality(of: .day, in: .year, for: now) ?? 172)
        let half = 6.1 + 2.1 * cos((day - 172) / 365 * 2 * .pi)
        let noon = calendar.timeZone.isDaylightSavingTime(for: now) ? 13.3 : 12.3
        return abs(hour - noon) < half
    }

    /// Wie lange eine Figur stehen bleibt: lang genug zum Erkennen, kurz genug, um nicht im Weg zu sein.
    /// Kurze Timer laufen bis zum Ende sichtbar mit, lange zeigen sich nur beim Stellen.
    func suggestedHold(now: Date = Date()) -> TimeInterval {
        switch self {
        case .timer(let end, let total): return total <= 15 * 60 ? max(1, end.timeIntervalSince(now)) : 15
        case .weather, .route: return 7
        case .check, .trash, .envelope: return 3.5
        case .clock, .calendar, .question: return 5
        case .outline, .form: return 600
        }
    }
}

extension Prefs {
    /// Der Schwarm formt Zeichen (Wetter, Timer, Umschlag …). Aus: er bleibt immer die Kugel.
    static var swarmFigures: Bool { UserDefaults.standard.object(forKey: "swarmFigures") as? Bool ?? true }
}

extension SwarmSignal {
    /// Nach einem gelungenen Werkzeugaufruf die passende Figur zeigen, falls es eine gibt.
    func showResult(ofTool name: String, output: String?, isError: Bool = false) {
        guard !isError, let output, let f = SwarmFigure.figure(forTool: name, output: output) else { return }
        show(f, hold: f.suggestedHold())
    }

    /// Timer gestellt: Der Ring läuft mit (kurze Timer bis zum Ende, lange nur zum Zeigen).
    func showTimer(end: Date, now: Date = Date()) {
        let f = SwarmFigure.timer(end: end, total: end.timeIntervalSince(now))
        show(f, hold: f.suggestedHold(now: now))
    }
}
