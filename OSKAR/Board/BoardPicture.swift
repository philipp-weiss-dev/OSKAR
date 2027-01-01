import CoreGraphics
import Foundation

/// Graphen, Zeichnungen, Balken und Abläufe als Züge des Schwarms. Ursprung oben links, in Punkten.
@MainActor
enum BoardPicture {
    /// Zahlen einer Anweisung („10 20 80 20“, „1, 2.5“, „-3..3“).
    nonisolated static func numbers(_ s: String) -> [Double] {
        let t = s.replacingOccurrences(of: "..", with: " ").replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "π", with: "pi")
        return t.matches(of: /(-?)(\d+(?:\.\d+)?)?(pi)?/).compactMap { m in
            guard m.2 != nil || m.3 != nil else { return nil }
            let v = (m.2.flatMap { Double($0) } ?? 1) * (m.3 == nil ? 1 : .pi)
            return m.1.isEmpty ? v : -v
        }.filter { abs($0) < 1e7 }
    }
    nonisolated static func parts(_ s: String) -> [String] { s.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }

    /// „Na+“ → Na⁺, „SO4 2-“ → SO₄²⁻, „H2O“ → H₂O, „P1“ → P₁. Alles andere bleibt, wie es ist.
    nonisolated static func chemical(_ raw: String) -> String {
        let s = raw.contains("$") ? raw : raw.replacingOccurrences(of: #"δ\s?\+"#, with: "δ⁺", options: .regularExpression).replacingOccurrences(of: #"δ\s?[-−–](?!\p{L})"#, with: "δ⁻", options: .regularExpression)
        if let m = s.wholeMatch(of: /([eδ])([+\-−–])/) { return m.1 + (m.2 == "+" ? "⁺" : "⁻") }
        guard let m = s.wholeMatch(of: /((?:\p{Lu}\p{Ll}?\d*)+)(?:\s*(\d?)([+\-−–]))?/), s.contains(where: { $0.isNumber || "+-−–".contains($0) }) else { return s }
        let low = Array("₀₁₂₃₄₅₆₇₈₉"), high = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
        func digits(_ t: Substring, _ d: [Character]) -> String { String(t.map { c in c.wholeNumberValue.map { $0 < 10 ? d[$0] : c } ?? c }) }
        return digits(m.1, low) + (m.2.map { digits($0, high) } ?? "") + (m.3.map { $0 == "+" ? "⁺" : "⁻" } ?? "")
    }
    static func label(_ raw: String, size: CGFloat) -> BoardBox {
        let s = chemical(raw)
        let math = s.contains("\\") || s.contains("^") || s.contains("_") || s.contains("=")
        // Mit Befehlen trennt der Fließtext selbst Wörter und Formel („Kraft \vec{F}“)
        return math && !s.contains("$") && !s.contains("\\") ? BoardMath.formula(s, size: size) : BoardMath.paragraph(s, size: size, width: 260, centered: true)
    }
    /// Beschriftung mit ihrer Mitte an einer Stelle.
    static func put(_ b: BoardBox, center c: CGPoint) -> [BoardInk] { b.inks.map { $0.moved(c.x - b.width / 2, c.y + (b.up - b.down) / 2) } }

    // MARK: Koordinatensystem

    struct Axes {
        var x: ClosedRange<Double>, y: ClosedRange<Double>
        var size: CGSize
        var unit: CGFloat   // Schriftgröße
        /// Zuletzt gezeichnete Funktion – darauf beziehen sich Tangente, Fläche und Punkte ohne y.
        var last: BoardFunction?
        var used = 0
        /// Wo Kurven und Zahlen sind – Beschriftungen weichen aus.
        var room = BoardRoom()
        var plot: CGRect { CGRect(x: unit * 0.4, y: unit * 0.6, width: size.width - unit * 1.2, height: size.height - unit * 1.2) }

        func at(_ px: Double, _ py: Double) -> CGPoint {
            CGPoint(x: plot.minX + plot.width * (px - x.lowerBound) / (x.upperBound - x.lowerBound), y: plot.maxY - plot.height * (py - y.lowerBound) / (y.upperBound - y.lowerBound))
        }
    }

    struct Plot { var f: BoardFunction; var label: String; var color: BoardColor?; var dashed: Bool }

    /// „x^2 - 1; -3..3; f(x)“ – Bereich und Beschriftung dürfen fehlen, ein zweiter Bereich gilt für y.
    static func read(_ l: BoardLine) -> (plot: Plot, x: ClosedRange<Double>?, y: ClosedRange<Double>?)? {
        let p = parts(l.body)
        guard let term = p.first, let f = BoardFunction.parse(term) else { return nil }
        var x: ClosedRange<Double>?, y: ClosedRange<Double>?, label: String?
        for s in p.dropFirst() where !s.isEmpty {
            let n = numbers(s)
            if s.contains(".."), n.count == 2, n[0] < n[1] {
                if s.lowercased().hasPrefix("y") || x != nil { y = n[0]...n[1] } else { x = n[0]...n[1] }
            } else { label = s }
        }
        return (Plot(f: f, label: label ?? "", color: l.color, dashed: l.dashed), x, y)
    }

    static func axes(_ plots: [Plot], x: ClosedRange<Double>?, y: ClosedRange<Double>?, size: CGSize, unit: CGFloat) -> Axes {
        let xs = x ?? -5...5
        if let y { return Axes(x: xs, y: y, size: size, unit: unit) }
        // Ausreißer an Polstellen sollen den Rest nicht plattdrücken
        var v = plots.flatMap { p in (0...240).map { p.f(xs.lowerBound + (xs.upperBound - xs.lowerBound) * Double($0) / 240) } }.filter { $0.isFinite }.sorted()
        if v.isEmpty { v = [-1, 1] }
        var lo = v[Int(Double(v.count - 1) * 0.03)], hi = v[Int(Double(v.count - 1) * 0.97)]
        let full = v[v.count - 1] - v[0]
        if full < (hi - lo) * 1.7 { lo = v[0]; hi = v[v.count - 1] }
        if hi - lo < 1e-9 { lo -= 1; hi += 1 }
        // Nulllinie mitzeigen, wenn sie in der Nähe liegt
        let span = hi - lo
        if lo > 0, lo < span * 1.2 { lo = 0 }
        if hi < 0, -hi < span * 1.2 { hi = 0 }
        let air = (hi - lo) * 0.1
        return Axes(x: xs, y: (lo - air)...(hi + air), size: size, unit: unit)
    }

    private static func step(_ span: Double, _ wanted: Double) -> Double {
        let raw = span / wanted, p = pow(10, floor(log10(raw))), f = raw / p
        return (f < 1.5 ? 1 : f < 3.5 ? 2 : f < 7.5 ? 5 : 10) * p
    }
    private static func number(_ v: Double) -> String {
        let s = abs(v - v.rounded()) < 1e-6 ? String(Int(v.rounded())) : String(format: "%.4g", v)
        return s.replacingOccurrences(of: "-", with: "−").replacingOccurrences(of: ".", with: ",")
    }

    static func grid(_ a: inout Axes, _ plots: [Plot] = []) -> [BoardInk] {
        a.room.limit = CGRect(origin: .zero, size: a.size)
        for p in plots {
            let q = (0...200).map { i -> CGPoint? in let x = a.x.lowerBound + (a.x.upperBound - a.x.lowerBound) * Double(i) / 200, y = p.f(x); return a.y.contains(y) ? a.at(x, y) : nil }
            for (u, v) in zip(q, q.dropFirst()) { if let u, let v { a.room.line([u, v], every: 5) } }
        }
        let r = a.plot, ox = min(max(0, a.x.lowerBound), a.x.upperBound), oy = min(max(0, a.y.lowerBound), a.y.upperBound), o = a.at(ox, oy), t: CGFloat = max(1.2, a.unit * 0.07)
        var out = BoardPen.arrow(from: CGPoint(x: r.minX, y: o.y), to: CGPoint(x: r.maxX + a.unit * 0.5, y: o.y), width: t, light: 0.6, head: a.unit * 0.42)
        out += BoardPen.arrow(from: CGPoint(x: o.x, y: r.maxY), to: CGPoint(x: o.x, y: r.minY - a.unit * 0.5), width: t, light: 0.6, head: a.unit * 0.42)
        a.room.line([CGPoint(x: r.minX, y: o.y), CGPoint(x: r.maxX, y: o.y)], every: 9); a.room.line([CGPoint(x: o.x, y: r.minY), CGPoint(x: o.x, y: r.maxY)], every: 9)
        let small = a.unit * 0.62
        // Ist π im Spiel, in Vielfachen davon teilen
        let pi = abs(a.x.upperBound / .pi - (a.x.upperBound / .pi).rounded()) < 0.01 && a.x.upperBound > 3
        let sx = pi ? step((a.x.upperBound - a.x.lowerBound) / .pi, 6) * .pi : step(a.x.upperBound - a.x.lowerBound, Double(max(3, r.width / (a.unit * 3.2)))), sy = step(a.y.upperBound - a.y.lowerBound, Double(max(3, r.height / (a.unit * 2.6))))
        func ticks(_ range: ClosedRange<Double>, _ s: Double) -> [Double] {
            let first = (range.lowerBound / s).rounded(.up)
            return (0..<24).map { (first + Double($0)) * s }.filter { $0 <= range.upperBound - (range.upperBound - range.lowerBound) * 0.02 && abs($0) > s * 0.01 }
        }
        var marks: [BoardInk] = []
        for v in ticks(a.x, sx) {
            let p = a.at(v, oy)
            marks += BoardPen.stroke([CGPoint(x: p.x, y: p.y - t * 2), CGPoint(x: p.x, y: p.y + t * 2)], width: t, light: 0.6)
            let k = (v / .pi * 100).rounded() / 100
            let name = pi ? (k == 1 ? "π" : k == -1 ? "−π" : number(k) + "π") : number(v)
            let b = BoardPen.write(name, .math, small, pace: 0.02)
            a.room.box(CGRect(x: p.x - b.width / 2, y: p.y + small * 0.95 - b.height / 2, width: b.width, height: b.height))
            marks += put(b, center: CGPoint(x: p.x, y: p.y + small * 0.95)).map(dim)
        }
        for v in ticks(a.y, sy) {
            // Läuft eine Kurve genau dort durch die Achse, bleibt die Zahl weg
            if plots.contains(where: { abs(a.at(ox, $0.f(ox)).y - a.at(ox, v).y) < small * 0.8 }) { continue }
            let p = a.at(ox, v), b = BoardPen.write(number(v), .math, small, pace: 0.02)
            marks += BoardPen.stroke([CGPoint(x: p.x - t * 2, y: p.y), CGPoint(x: p.x + t * 2, y: p.y)], width: t, light: 0.6)
            // Links der Achse, außer sie liegt ganz am linken Rand
            let left = p.x - b.width - small * 0.5 > 0
            a.room.box(CGRect(x: left ? p.x - b.width - small * 0.5 : p.x + small * 0.5, y: p.y - b.height / 2, width: b.width, height: b.height))
            marks += put(b, center: CGPoint(x: left ? p.x - b.width / 2 - small * 0.5 : p.x + b.width / 2 + small * 0.5, y: p.y)).map(dim)
        }
        return out + marks
    }
    private static func dim(_ i: BoardInk) -> BoardInk { var i = i; i.light = 0.62; return i }

    /// Kurve innerhalb des Rahmens; an Polstellen und Rändern unterbrochen.
    static func curve(_ p: Plot, _ a: inout Axes) -> [BoardInk] {
        let colors: [BoardColor?] = [nil, .gelb, .gruen, .rosa, .orange]
        let color = p.color ?? colors[a.used % colors.count]
        a.used += 1; a.last = p.f
        let n = max(80, Int(a.plot.width)), span = a.x.upperBound - a.x.lowerBound, high = a.y.upperBound - a.y.lowerBound
        var runs: [[CGPoint]] = [[]], before: (x: Double, y: Double)?
        for i in 0...n {
            let x = a.x.lowerBound + span * Double(i) / Double(n), y = p.f(x)
            guard y.isFinite else { runs.append([]); before = nil; continue }
            let inside = a.y.contains(y)
            if let b = before, a.y.contains(b.y) != inside, abs(y - b.y) < high * 0.6 {
                // Genau am Rahmen enden
                let edge = (inside ? b.y : y) > a.y.upperBound ? a.y.upperBound : a.y.lowerBound, f = (edge - b.y) / (y - b.y)
                runs[runs.count - 1].append(a.at(b.x + (x - b.x) * f, edge))
                if !inside { runs.append([]) }
            } else if let b = before, abs(y - b.y) > high * 0.6 { runs.append([]) }
            if inside { runs[runs.count - 1].append(a.at(x, y)) }
            before = (x, y)
        }
        let kept = runs.filter { $0.count > 1 }
        var out = kept.flatMap { BoardPen.stroke($0, width: a.unit * 0.13, color: color, dashed: p.dashed, speed: 420, piece: 16) }
        if !p.label.isEmpty, let run = kept.max(by: { $0.count < $1.count }), run.count > 8 {
            // Am liebsten ans rechte Ende der Kurve, sonst irgendwo an sie, wo Platz ist
            let b = label(p.label, size: a.unit * 0.85).tinted(color), w = CGSize(width: b.width, height: b.height)
            let spots = [0.96, 0.86, 0.75, 0.62, 0.05, 0.16, 0.3, 0.45].enumerated().flatMap { (k, f) -> [(at: CGPoint, off: CGFloat)] in
                BoardRoom.around(run[Int(CGFloat(run.count - 1) * f)], w, rx: 0, ry: 0, gap: a.unit * 0.35, first: 180).prefix(16).map { ($0.at, $0.off + CGFloat(k) * 0.7) }
            }
            out += put(b, center: a.room.place(w, spots))
        }
        return out
    }

    static func point(_ l: BoardLine, _ a: inout Axes) -> [BoardInk] {
        let p = parts(l.body), n = numbers(p[0])
        guard let x = n.first, let y = n.count > 1 ? n[1] : a.last?(x), y.isFinite else { return [] }
        let c = a.at(x, y), r = a.unit * 0.2, color = l.color ?? .gelb
        guard CGRect(origin: .zero, size: a.size).insetBy(dx: -4, dy: -4).contains(c) else { return [] }
        var out = [BoardPen.fill(BoardPen.ellipse(c, r, r, steps: 20), color: color, light: 1, seconds: 0.25)]
        if p.count > 1, !p[1].isEmpty {
            let b = label(p[1], size: a.unit * 0.85).tinted(color), w = CGSize(width: b.width, height: b.height)
            out += put(b, center: a.room.place(w, BoardRoom.around(c, w, rx: r, ry: r, gap: a.unit * 0.2, first: 45)))
        }
        return out
    }

    static func tangent(_ l: BoardLine, _ a: inout Axes) -> [BoardInk] {
        let p = parts(l.body)
        guard let f = a.last, let x = numbers(p[0]).first, case let y = f(x), case let m = f.slope(x), y.isFinite, m.isFinite else { return [] }
        // Gleich lang, egal wie steil
        let o = a.at(x, y), q = a.at(x + 1, y + m), d = CGVector(dx: q.x - o.x, dy: q.y - o.y), len = hypot(d.dx, d.dy)
        let half = min(a.plot.width, a.plot.height) * 0.42, r = a.plot
        func reach(_ s: CGFloat) -> CGPoint {
            var k = half
            while k > 4, !r.insetBy(dx: -2, dy: -2).contains(CGPoint(x: o.x + s * d.dx / len * k, y: o.y + s * d.dy / len * k)) { k -= 3 }
            return CGPoint(x: o.x + s * d.dx / len * k, y: o.y + s * d.dy / len * k)
        }
        let color = l.color ?? .gelb, end = reach(1)
        a.room.line([reach(-1), end], every: 5)
        var out = BoardPen.stroke([reach(-1), end], width: a.unit * 0.11, color: color, dashed: l.dashed, speed: 380)
        out.append(BoardPen.fill(BoardPen.ellipse(o, a.unit * 0.18, a.unit * 0.18, steps: 20), color: color, light: 1, seconds: 0.15))
        if p.count > 1, !p[1].isEmpty {
            let b = label(p[1], size: a.unit * 0.85).tinted(color), w = CGSize(width: b.width, height: b.height)
            out += put(b, center: a.room.place(w, [end, reach(-1)].enumerated().flatMap { (k, q) in BoardRoom.around(q, w, rx: 0, ry: 0, gap: a.unit * 0.3, first: 0).map { ($0.at, $0.off + CGFloat(k)) } }))
        }
        return out
    }

    /// Fläche zwischen Kurve und x-Achse, als Schraffur, die sich füllt.
    static func area(_ l: BoardLine, _ a: Axes) -> [BoardInk] {
        let n = numbers(parts(l.body)[0])
        guard let f = a.last, n.count > 1, n[0] < n[1] else { return [] }
        let lo = max(n[0], a.x.lowerBound), hi = min(n[1], a.x.upperBound), color = l.color ?? .tuerkis
        guard lo < hi else { return [] }
        let count = max(4, min(90, Int((a.at(hi, 0).x - a.at(lo, 0).x) / 5)))
        let clamp = { (v: Double) in min(a.y.upperBound, max(a.y.lowerBound, v)) }
        return (0...count).compactMap { i in
            let x = lo + (hi - lo) * Double(i) / Double(count), y = f(x)
            guard y.isFinite else { return nil }
            let p = a.at(x, clamp(0)), q = a.at(x, clamp(y))
            guard abs(p.y - q.y) > 1 else { return nil }
            let edge = i == 0 || i == count
            return BoardInk(path: CGPath(rect: CGRect(x: p.x - (edge ? 0.8 : 0.55), y: min(p.y, q.y), width: edge ? 1.6 : 1.1, height: abs(p.y - q.y)), transform: nil), color: color, light: edge ? 0.9 : 0.5, seconds: 1.1 / Double(count))
        }
    }

    // MARK: Balken und Abläufe

    /// „Mo 3; Di 5; Mi 2“
    static func bars(_ l: BoardLine, width: CGFloat, height: CGFloat, unit: CGFloat) -> (inks: [BoardInk], size: CGSize)? {
        let raw = l.body.contains(";") ? l.body.components(separatedBy: ";") : l.body.components(separatedBy: ", ")
        let rows = raw.compactMap { r -> (name: String, value: Double, shown: String)? in
            guard let m = r.trimmingCharacters(in: .whitespaces).firstMatch(of: /^(.*?)[\s:=]*(-?\d+(?:[.,]\d+)?)\s*(\S{0,4})$/), let v = Double(m.2.replacingOccurrences(of: ",", with: ".")) else { return nil }
            return (String(m.1), v, String(m.2).replacingOccurrences(of: ".", with: ",") + (m.3.isEmpty ? "" : " " + m.3))
        }.prefix(9)
        guard !rows.isEmpty, let top = rows.map({ abs($0.value) }).max(), top > 0 else { return nil }
        let small = unit * 0.8, slot = min(width / CGFloat(rows.count), unit * 5), w = min(slot * 0.62, unit * 2.8), names = rows.map { BoardMath.paragraph($0.name, size: small, width: slot * 0.94, centered: true) }
        let foot = (names.map(\.height).max() ?? 0) + small * 0.7, room = height - foot - small * 1.7, floor = small * 1.7 + room
        let colors: [BoardColor?] = l.color.map { [$0] } ?? [nil, .tuerkis, .gelb, .rosa, .gruen, .orange]
        var out = BoardPen.stroke([CGPoint(x: 0, y: floor), CGPoint(x: slot * CGFloat(rows.count), y: floor)], width: unit * 0.09, light: 0.6)
        for (i, r) in rows.enumerated() {
            let mid = slot * (CGFloat(i) + 0.5), h = max(2, room * abs(r.value) / top), color = colors[i % colors.count], n = max(1, Int(h / 5))
            for k in 0..<n {   // wächst Zeile für Zeile nach oben
                let y = floor - unit * 0.12 - h * CGFloat(k + 1) / CGFloat(n)
                out.append(BoardInk(path: CGPath(rect: CGRect(x: mid - w / 2, y: y, width: w, height: h / CGFloat(n) * 0.62), transform: nil), color: color, light: 0.75, seconds: 0.45 / Double(n)))
            }
            out += put(BoardPen.write(r.shown, .math, small, pace: 0.03).tinted(color), center: CGPoint(x: mid, y: floor - h - small * 0.85))
            out += names[i].inks.map { $0.moved(mid - names[i].width / 2, floor + small * 0.6 + names[i].up) }
        }
        return (out, CGSize(width: slot * CGFloat(rows.count), height: height))
    }

    /// „Sonne -> Pflanze -> Zucker“: Kästen mit Pfeilen, nebeneinander oder – wenn es zu breit wird – untereinander.
    static func flow(_ l: BoardLine, width: CGFloat, unit: CGFloat) -> (inks: [BoardInk], size: CGSize)? {
        let steps = l.body.replacingOccurrences(of: #"\s*(-+>|→|=>|⇒)\s*"#, with: "\u{1}", options: .regularExpression).split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(8)
        guard !steps.isEmpty else { return nil }
        let pad = unit * 0.7, gap = unit * 1.9, t = unit * 0.1
        var texts = steps.map { BoardMath.paragraph($0, size: unit, width: unit * 9, centered: true) }
        let across = texts.reduce(0) { $0 + $1.width + 2 * pad } + gap * CGFloat(texts.count - 1), tall = across > width
        if tall { texts = steps.map { BoardMath.paragraph($0, size: unit, width: min(width - 2 * pad, unit * 18), centered: true) } }
        let w = texts.map(\.width).max()! + 2 * pad, h = texts.map(\.height).max()! + 1.5 * pad
        var out: [BoardInk] = [], at: CGFloat = 0
        for (i, b) in texts.enumerated() {
            let own = tall ? CGSize(width: w, height: b.height + 1.4 * pad) : CGSize(width: b.width + 2 * pad, height: h)
            let r = CGRect(origin: tall ? CGPoint(x: 0, y: at) : CGPoint(x: at, y: 0), size: own)
            out += BoardPen.stroke(BoardPen.frame(r, corner: unit * 0.6), width: t, color: l.color, light: 0.8, speed: 1100)
            out += put(b.tinted(l.color), center: CGPoint(x: r.midX, y: r.midY))
            at += (tall ? own.height : own.width) + (tall ? gap * 0.8 : gap)
            if i < texts.count - 1 {
                out += tall ? BoardPen.arrow(from: CGPoint(x: w / 2, y: r.maxY + t * 3), to: CGPoint(x: w / 2, y: at - t * 3), width: t * 1.2, color: .gelb, head: unit * 0.5)
                    : BoardPen.arrow(from: CGPoint(x: r.maxX + t * 3, y: h / 2), to: CGPoint(x: at - t * 3, y: h / 2), width: t * 1.2, color: .gelb, head: unit * 0.5)
            }
        }
        return (out, tall ? CGSize(width: w, height: at - gap * 0.8) : CGSize(width: at - gap, height: h))
    }
}
