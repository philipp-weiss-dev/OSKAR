import CoreGraphics
import CoreText
import Foundation
import simd
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Ein Zug des Schwarms: ein Buchstabe oder ein Stück Linie. Koordinaten in Punkten, y nach unten.
struct BoardInk: @unchecked Sendable {
    var path: CGPath
    var color: BoardColor?
    /// Helligkeit relativ zur normalen Schrift.
    var light: CGFloat = 1
    /// So lange braucht der Schwarm dafür.
    var seconds: Double
    var box: CGRect { path.boundingBoxOfPath }

    func moved(_ x: CGFloat, _ y: CGFloat) -> BoardInk {
        var t = CGAffineTransform(translationX: x, y: y), i = self
        i.path = path.copy(using: &t) ?? path
        return i
    }
    func scaled(_ k: CGFloat) -> BoardInk {
        var t = CGAffineTransform(scaleX: k, y: k), i = self
        i.path = path.copy(using: &t) ?? path
        return i
    }

    /// Plätze der Punkte: gleichmäßig über die Fläche gestreut, nie zwei dicht beieinander. Immer gleich für denselben Zug.
    func grains(gap: CGFloat = 1.75, most: Int = 90) -> [SIMD2<Float>] {
        let b = box
        guard b.width.isFinite, b.height.isFinite, !b.isNull, b.width < 4000, b.height < 4000 else { return [] }
        let k: CGFloat = 2, w = max(1, Int((b.width * k).rounded(.up)) + 2), h = max(1, Int((b.height * k).rounded(.up)) + 2)
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { m in
            guard let c = CGContext(data: m.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            c.translateBy(x: 1, y: CGFloat(h) - 1); c.scaleBy(x: k, y: -k); c.translateBy(x: -b.minX, y: -b.minY)
            c.setFillColor(gray: 1, alpha: 1); c.addPath(path); c.fillPath()
        }
        var on: [Int] = []
        for i in px.indices where px[i] > 120 { on.append(i) }
        guard !on.isEmpty else { return [SIMD2(Float(b.midX), Float(b.midY))] }
        // Reihenfolge mischen, ohne zu würfeln: Schritt teilerfremd zur Anzahl
        var step = max(1, Int(Double(on.count) * 0.618))
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        while gcd(step, on.count) != 1 { step += 1 }
        let cell = max(1, Int(gap * k)), cols = w / cell + 1, need = Float((gap * k) * (gap * k))
        var taken = [SIMD2<Float>?](repeating: nil, count: cols * (h / cell + 1)), out: [SIMD2<Float>] = []
        var at = 0
        for _ in on.indices {
            at = (at + step) % on.count
            let x = on[at] % w, y = on[at] / w, p = SIMD2(Float(x), Float(y)), cx = x / cell, cy = y / cell
            var free = true
            for ny in max(0, cy - 1)...min(h / cell, cy + 1) where free {
                for nx in max(0, cx - 1)...min(cols - 1, cx + 1) { if let q = taken[ny * cols + nx], simd_distance_squared(p, q) < need { free = false; break } }
            }
            guard free else { continue }
            taken[cy * cols + cx] = p
            out.append(SIMD2(Float(b.minX), Float(b.minY)) + (p - 1) / Float(k))
            if out.count >= most { break }
        }
        return out
    }
}

/// Gesetztes Stück mit Grundlinie: `inks` liegen relativ zum Anfang der Grundlinie, nach oben negativ.
struct BoardBox {
    var width: CGFloat = 0
    var up: CGFloat = 0
    var down: CGFloat = 0
    var inks: [BoardInk] = []

    var height: CGFloat { up + down }

    mutating func place(_ b: BoardBox, x: CGFloat, y: CGFloat = 0) {
        inks += b.inks.map { $0.moved(x, y) }
        up = max(up, b.up - y); down = max(down, b.down + y); width = max(width, x + b.width)
    }
    mutating func append(_ b: BoardBox, gap: CGFloat = 0) { place(b, x: width + gap) }
    func scaled(_ k: CGFloat) -> BoardBox { BoardBox(width: width * k, up: up * k, down: down * k, inks: inks.map { $0.scaled(k) }) }
    func tinted(_ c: BoardColor?) -> BoardBox {
        guard let c else { return self }
        var b = self
        for i in b.inks.indices where b.inks[i].color == nil { b.inks[i].color = c }
        return b
    }
}

/// Zeichnet Schrift und Linien als Züge.
@MainActor
enum BoardPen {
    enum Face { case text, title, math, slanted }

    private static var fonts: [String: CTFont] = [:]
    static func font(_ face: Face, _ size: CGFloat) -> CTFont {
        let key = "\(face)|\(size)"
        if let f = fonts[key] { return f }
        #if os(macOS)
        let plain = NSFont.systemFont(ofSize: size, weight: face == .title ? .semibold : .medium)
        let f = plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
        #else
        let plain = UIFont.systemFont(ofSize: size, weight: face == .title ? .semibold : .medium)
        let f = plain.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? plain
        #endif
        if fonts.count > 60 { fonts.removeAll() }
        fonts[key] = f as CTFont
        return f as CTFont
    }

    /// Ein Wort oder Zeichen. Jeder Buchstabe ist ein eigener Zug.
    static func write(_ s: String, _ face: Face, _ size: CGFloat, pace: Double = 0.045) -> BoardBox {
        let f = font(face, size)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): f]))
        var up: CGFloat = 0, down: CGFloat = 0
        var box = BoardBox(width: CGFloat(CTLineGetTypographicBounds(line, &up, &down, nil)))
        box.up = CTFontGetCapHeight(f) * 1.04; box.down = size * 0.22
        let slant: CGFloat = face == .slanted ? 0.2 : 0
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &at)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let own = attributes[kCTFontAttributeName].map { $0 as! CTFont } ?? f
            for i in 0..<n {
                var t = CGAffineTransform(a: 1, b: 0, c: slant, d: -1, tx: at[i].x, ty: -at[i].y)
                guard let p = CTFontCreatePathForGlyph(own, glyphs[i], &t), !p.isEmpty else { continue }
                box.inks.append(BoardInk(path: p, seconds: pace))
            }
        }
        return box
    }

    /// Linienzug, in Stücke geteilt, damit man ihn wachsen sieht.
    static func stroke(_ p: [CGPoint], width: CGFloat, color: BoardColor? = nil, light: CGFloat = 1, dashed: Bool = false, speed: CGFloat = 700, piece: CGFloat = 26) -> [BoardInk] {
        guard p.count > 1 else { return [] }
        var out: [BoardInk] = [], run: [CGPoint] = [p[0]], length: CGFloat = 0, solid = true
        let every = dashed ? width * 4.2 : piece
        func close() {
            if run.count > 1, solid || !dashed {
                let m = CGMutablePath(); m.addLines(between: run)
                out.append(BoardInk(path: m.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4), color: color, light: light, seconds: Double(length / speed)))
            }
            run = [run[run.count - 1]]; length = 0; solid.toggle()
        }
        for q in p.dropFirst() {
            var a = run[run.count - 1]
            var d = hypot(q.x - a.x, q.y - a.y)
            while length + d >= every, d > 0.01 {
                let f = (every - length) / d
                a = CGPoint(x: a.x + (q.x - a.x) * f, y: a.y + (q.y - a.y) * f)
                run.append(a); length = every; close()
                d = hypot(q.x - a.x, q.y - a.y)
            }
            if d > 0.01 { run.append(q); length += d }
        }
        if length > 0.2 { close() }
        return out
    }

    static func arrow(from a: CGPoint, to b: CGPoint, width: CGFloat, color: BoardColor? = nil, light: CGFloat = 1, dashed: Bool = false, head: CGFloat = 9) -> [BoardInk] {
        let l = hypot(b.x - a.x, b.y - a.y)
        guard l > 0.5 else { return [] }
        let d = CGVector(dx: (b.x - a.x) / l, dy: (b.y - a.y) / l), h = min(head, l * 0.6)
        let wing = { (s: CGFloat) in CGPoint(x: b.x - d.dx * h - d.dy * h * 0.55 * s, y: b.y - d.dy * h + d.dx * h * 0.55 * s) }
        return stroke([a, b], width: width, color: color, light: light, dashed: dashed) + stroke([wing(1), b, wing(-1)], width: width, color: color, light: light, piece: 200)
    }

    static func ellipse(_ c: CGPoint, _ rx: CGFloat, _ ry: CGFloat, from: CGFloat = 90, to: CGFloat = -270, steps: Int = 72) -> [CGPoint] {
        (0...steps).map { i in
            let a = (from + (to - from) * CGFloat(i) / CGFloat(steps)) * .pi / 180
            return CGPoint(x: c.x + cos(a) * rx, y: c.y - sin(a) * ry)
        }
    }
    static func frame(_ r: CGRect, corner: CGFloat) -> [CGPoint] {
        let c = min(corner, r.width / 2, r.height / 2)
        let p = ellipse(CGPoint(x: r.maxX - c, y: r.minY + c), c, c, from: 90, to: 0, steps: 6) + ellipse(CGPoint(x: r.maxX - c, y: r.maxY - c), c, c, from: 0, to: -90, steps: 6)
            + ellipse(CGPoint(x: r.minX + c, y: r.maxY - c), c, c, from: -90, to: -180, steps: 6) + ellipse(CGPoint(x: r.minX + c, y: r.minY + c), c, c, from: 180, to: 90, steps: 6)
        return p + [p[0]]
    }
    static func fill(_ p: [CGPoint], color: BoardColor?, light: CGFloat = 0.28, seconds: Double = 0.4) -> BoardInk {
        let m = CGMutablePath(); m.addLines(between: p); m.closeSubpath()
        return BoardInk(path: m, color: color, light: light, seconds: seconds)
    }

    // MARK: Bild

    /// Malt Züge als leuchtende Punktreihen auf einer schwachen, scharfen Linie. `pixels`: Bildpunkte je Punkt.
    nonisolated static func image(_ inks: [BoardInk], grains: [[SIMD2<Float>]], area: CGRect, pixels: CGFloat, base: Persona.RGB) -> CGImage? {
        let w = Int((area.width * pixels).rounded(.up)), h = Int((area.height * pixels).rounded(.up))
        guard w > 0, h > 0, w < 6000, h < 6000,
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: pixels, y: -pixels); c.translateBy(x: -area.minX, y: -area.minY)
        func paint(_ c: Persona.RGB, _ a: CGFloat) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: a) }
        // Eigene Farbe zuerst, Kreide darüber: Eine rote Strecke auf einem blauen Dreieck bleibt rot
        var tones: [BoardColor?] = [nil]
        for i in inks where !tones.contains(i.color) { tones.append(i.color) }
        for tone in tones {
            let own = tone?.rgb ?? base, hot = own.mix(.white, tone == nil ? 0.45 : 0.3)
            for light in Set(inks.filter { $0.color == tone }.map(\.light)).sorted() {
                let lines = CGMutablePath(), dots = CGMutablePath()
                for (i, k) in inks.enumerated() where k.color == tone && k.light == light {
                    lines.addPath(k.path)
                    for g in grains[i] { dots.addEllipse(in: CGRect(x: CGFloat(g.x) - 0.72, y: CGFloat(g.y) - 0.72, width: 1.44, height: 1.44)) }
                }
                // Scharfe Linie darunter, damit es auch klein lesbar bleibt; darum ein Schein, darauf die Punkte
                c.saveGState()
                c.setShadow(offset: .zero, blur: 5.5 * pixels, color: paint(own, 0.85 * light))
                c.setFillColor(paint(own, min(1, (tone == nil ? 0.62 : 0.86) * light))); c.addPath(lines); c.fillPath()
                c.restoreGState()
                c.setFillColor(paint(hot, min(1, light))); c.addPath(dots); c.fillPath()
            }
        }
        return c.makeImage()
    }
}
