#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI
import simd

/// Lichtspuren, feiner Staub und Druckwellen über dem tanzenden Schwarm. Zeichnet die Grafikkarte, damit Tausende Punkte
/// flüssig bleiben; ohne Musik ist die Ebene ausgeblendet.
struct DanceLights: NSViewRepresentable {
    let view: DanceLightsView
    func makeNSView(context: Context) -> DanceLightsView { view }
    func updateNSView(_ v: DanceLightsView, context: Context) {}
}

final class DanceLightsView: NSView {
    private let metal = CAMetalLayer()
    private var dots: [SwarmOverlayRenderer.Dot] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        metal.device = SwarmOverlayRenderer.shared?.device
        metal.pixelFormat = SwarmOverlayRenderer.format
        metal.isOpaque = false
        metal.framebufferOnly = true
        metal.isHidden = true
        layer?.addSublayer(metal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Vom Renderer nach jedem Schritt der Engine.
    func draw(_ e: SwarmEngine, base: SwarmView.Palette, second: SwarmView.Palette, size: CGSize) {
        guard let renderer = SwarmOverlayRenderer.shared, let window, window.occlusionState.contains(.visible),
              e.dance.visible > 0.005, size.width > 10, size.height > 10 else {
            if !metal.isHidden { set { metal.isHidden = true } }
            return
        }
        let k = window.backingScaleFactor, pixels = CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        set {
            metal.isHidden = false
            metal.frame = CGRect(origin: .zero, size: size); metal.contentsScale = k
            if metal.drawableSize != pixels { metal.drawableSize = pixels }
        }
        Self.build(e, base: base, second: second, size: SIMD2(Float(size.width), Float(size.height)), into: &dots)
        guard let next = metal.nextDrawable() else { return }
        renderer.draw(dots, size: SIMD2(Float(size.width), Float(size.height)), into: next.texture, present: next)
    }
    private func set(_ change: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit() }

    static func build(_ e: SwarmEngine, base: SwarmView.Palette, second: SwarmView.Palette, size: SIMD2<Float>, into dots: inout [SwarmOverlayRenderer.Dot]) {
        dots.removeAll(keepingCapacity: true)
        // Neben einem Werk tanzt er klein an seinem Platz – der Staub mit ihm, dichter und deshalb schwächer
        let seat = e.seat, scale = min(size.x, size.y) * 0.30 * seat.z, mid = SIMD2(size.x * seat.x, size.y * seat.y)
        let show = e.dance.visible * e.presence * (1 - e.figureAmount) * (1 - e.hostAmount) * (0.35 + 0.65 * seat.z)
        guard show > 0.005 else { return }
        func color(_ c: Persona.RGB) -> SIMD3<Float> { SIMD3(Float(c.r), Float(c.g), Float(c.b)) }
        let one = color(base.inner.mix(base.outer, 0.45)), two = color(second.inner.mix(second.outer, 0.45))
        let unit = max(0.7 * min(1, 0.4 + seat.z), min(1.8, scale / 200))
        func project(_ v: SIMD3<Float>) -> (SIMD2<Float>, Float) {
            let q = 3 / (3 - min(2, v.z))
            return (SIMD2(mid.x + v.x * q * scale, mid.y - v.y * q * scale), q)
        }
        e.dance.eachTrail { dust, pos, tail, light, other in
            let (a, q) = project(pos), (b, _) = project(tail)
            let run = (a - b) * 0.5, length = simd_length(run)
            if !dust, length < 1.5 { return }
            let depth = 0.35 + 0.65 * max(0, min(1, (pos.z + 1.3) / 2.6))
            // Lange Spuren werden schwächer: gleich viel Licht, nur verteilt
            let thin = 1 / (1 + 0.035 * length / unit)
            let bright = min(1, light * depth * thin * (dust ? 0.62 : 0.42)) * show
            let c = other ? two : one
            dots.append(.init(center: a - run, radius: (dust ? 1.5 : 2.4) * unit * q, kind: 3, color: SIMD4(c, bright), extra: SIMD4(0.9, run.x, run.y, 0)))
        }
        for w in e.dance.waves {
            let t = min(1, w.age / w.life), open = 1 - pow(1 - t, 2.6), fade = (1 - t) * (1 - t)
            dots.append(.init(center: mid, radius: scale * (0.3 + 3.4 * open), kind: 4, color: SIMD4((one + two) * 0.5, 0.3 * fade * fade * min(1, w.size) * show), extra: SIMD4(1, 0, 0, 0)))
        }
    }
}
#endif
