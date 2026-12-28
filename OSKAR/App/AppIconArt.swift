import CoreGraphics
import Foundation

/// Zeichnet OSKARs App-Icon: eine Kugel aus glühenden Punkten (wie der Schwarm in der App), in jeder Persona-Farbe.
/// Nur CoreGraphics und ohne Bezug zum Rest der App – `Tools/render-app-icon.sh` übersetzt diese Datei mit.
enum AppIconArt {
    /// Persona-Farbe (sRGB, 0…1).
    struct Tint { var r: Double, g: Double, b: Double }

    /// Farbtöne des Icons. Ohne `tint`: OSKARs eigenes Blau, von Hand abgestimmt (Display P3).
    private struct Tones {
        typealias RGB = (r: Double, g: Double, b: Double)
        var space = CGColorSpace(name: CGColorSpace.displayP3)!
        var bgInner: RGB = (0.035, 0.075, 0.19), bgOuter: RGB = (0.012, 0.02, 0.06)
        var coreInner: RGB = (0.25, 0.55, 1), coreMid: RGB = (0.15, 0.35, 0.9), coreOuter: RGB = (0.1, 0.25, 0.8)
        var glowInner: RGB = (0.45, 0.75, 1), glowMid: RGB = (0.12, 0.42, 1), glowOuter: RGB = (0.08, 0.3, 1)
        var dot: RGB = (0.82, 0.93, 1)

        init(_ tint: Tint?) {
            guard let t = tint else { return }
            // Persona-Farben sind sRGB – so trifft das Icon denselben Ton wie die Wolke
            space = CGColorSpace(name: CGColorSpace.sRGB)!
            func dark(_ k: Double) -> RGB { (t.r * k, t.g * k, t.b * k) }
            func light(_ k: Double) -> RGB { (t.r + (1 - t.r) * k, t.g + (1 - t.g) * k, t.b + (1 - t.b) * k) }
            bgInner = dark(0.17); bgOuter = dark(0.055)
            coreInner = light(0.15); coreMid = dark(0.9); coreOuter = dark(0.8)
            glowInner = light(0.4); glowMid = light(0); glowOuter = light(0)
            dot = light(0.82)
        }

        func color(_ c: RGB, _ alpha: Double = 1) -> CGColor {
            CGColor(colorSpace: space, components: [c.r, c.g, c.b, alpha].map { CGFloat($0) })!
        }
    }

    private struct RNG { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) } }

    static func render(size: Int, macStyle: Bool, tint: Tint? = nil) -> CGImage {
        let tones = Tones(tint)
        let S = CGFloat(size)
        let cs = CGColorSpace(name: CGColorSpace.displayP3)!
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: (macStyle ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
        ctx.interpolationQuality = .high

        // Mac: abgerundetes Quadrat mit Rand (Big-Sur-Raster: 824/1024 Fläche), iOS: volle Fläche (System rundet ab)
        let inset: CGFloat = macStyle ? S * 100 / 1024 : 0
        let rect = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
        let W = rect.width
        if macStyle {
            let path = CGPath(roundedRect: rect, cornerWidth: W * 0.2237, cornerHeight: W * 0.2237, transform: nil)
            // dezenter Schatten
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -S * 0.012), blur: S * 0.03, color: CGColor(gray: 0, alpha: 0.45))
            ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(path); ctx.clip()
        }

        // Hintergrund: sehr dunkler Ton der Farbe (OSKAR: Nachtblau), zur Mitte hin leicht aufgehellt
        let bg = CGGradient(colorsSpace: cs, colors: [
            tones.color(tones.bgInner),
            tones.color(tones.bgOuter),
        ] as CFArray, locations: [0, 1])!
        let c = CGPoint(x: rect.midX, y: rect.midY)
        ctx.drawRadialGradient(bg, startCenter: c, startRadius: 0, endCenter: c, endRadius: W * 0.75, options: [.drawsAfterEndLocation])

        // Lichtkern
        let core = CGGradient(colorsSpace: cs, colors: [
            tones.color(tones.coreInner, 0.55),
            tones.color(tones.coreMid, 0.18),
            tones.color(tones.coreOuter, 0),
        ] as CFArray, locations: [0, 0.45, 1])!
        ctx.drawRadialGradient(core, startCenter: c, startRadius: 0, endCenter: c, endRadius: W * 0.45, options: [])

        // Punkte auf einer leicht organisch verformten Kugel
        let n = 300
        let golden = Double.pi * (3 - sqrt(5))
        var rng = RNG(s: 42)
        let tiltX = 0.42, tiltY = -0.55
        var dots: [(x: Double, y: Double, z: Double, b: Double)] = []
        for i in 0..<n {
            let y = 1 - Double(i) / Double(n - 1) * 2
            let r = sqrt(max(0, 1 - y * y))
            let th = golden * Double(i)
            var p = (x: cos(th) * r, y: y, z: sin(th) * r)
            // sanfte Verformung + individuelle Schale
            let deform = 1 + 0.06 * sin(p.x * 2.1 + 0.7) * cos(p.y * 1.7 - 0.3)
            let shell = 0.86 + rng.next() * 0.26
            let k = deform * shell
            p = (p.x * k, p.y * k, p.z * k)
            // Neigung, damit die Kugel räumlich wirkt
            let y1 = p.y * cos(tiltX) - p.z * sin(tiltX), z1 = p.y * sin(tiltX) + p.z * cos(tiltX)
            let x2 = p.x * cos(tiltY) + z1 * sin(tiltY), z2 = -p.x * sin(tiltY) + z1 * cos(tiltY)
            dots.append((x2, y1, z2, 0.55 + 0.45 * rng.next()))
        }
        dots.sort { $0.z < $1.z }

        let radius = W * 0.30
        let focal = 3.2
        ctx.setBlendMode(.plusLighter)
        let glow = CGGradient(colorsSpace: cs, colors: [
            tones.color(tones.glowInner, 0.85),
            tones.color(tones.glowMid, 0.3),
            tones.color(tones.glowOuter, 0),
        ] as CFArray, locations: [0, 0.35, 1])!
        for d in dots {
            let persp = focal / (focal - d.z)
            let px = c.x + CGFloat(d.x * persp) * radius
            let py = c.y + CGFloat(d.y * persp) * radius
            let depth = (d.z + 1.2) / 2.4
            let bright = d.b * (0.3 + 0.7 * depth)

            let g = W * 0.03 * CGFloat(persp * (0.7 + bright * 0.5))
            ctx.saveGState()
            ctx.setAlpha(CGFloat(bright))
            ctx.drawRadialGradient(glow, startCenter: CGPoint(x: px, y: py), startRadius: 0,
                                   endCenter: CGPoint(x: px, y: py), endRadius: g, options: [])
            ctx.restoreGState()

            let dot = W * 0.0058 * CGFloat(persp * (0.75 + bright * 0.45))
            ctx.setFillColor(tones.color(tones.dot, min(1, bright * 1.1)))
            ctx.fillEllipse(in: CGRect(x: px - dot, y: py - dot, width: dot * 2, height: dot * 2))
        }
        return ctx.makeImage()!
    }
}
