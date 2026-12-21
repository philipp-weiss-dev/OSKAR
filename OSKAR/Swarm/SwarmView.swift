import SwiftUI
import simd

/// OSKARs Gestalt: ein Schwarm blau glühender Kügelchen, perspektivisch projiziert
/// und additiv geblendet, damit sich überlagernde Partikel zu Licht verdichten.
struct SwarmView: View {
    var signal: SwarmSignal = .shared
    @State private var engine = SwarmEngine()
    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas(rendersAsynchronously: false) { ctx, size in
                let now = timeline.date
                let dt = engine.lastFrame.map { now.timeIntervalSince($0) } ?? 1.0 / 60
                engine.lastFrame = now
                // Persona-Farbe sanft überblenden (rastet am Ende exakt ein, damit OSKARs Blau unverändert bleibt)
                let target = signal.previewColor ?? signal.color
                let cur = engine.shownColor ?? target
                let next = cur.mix(target, min(1, dt * 2.5))
                engine.shownColor = abs(next.r - target.r) + abs(next.g - target.g) + abs(next.b - target.b) < 0.003 ? target : next

                // Pegel klingt von selbst ab (Wort-Impulse beim Sprechen)
                signal.level *= Float(exp(-dt * 3))
                // Abschnitt des laufenden Songs (kann an einem Drop kurz einen Gefühls-Akzent setzen → vor der Emotion lesen)
                let music = signal.musicFrame()
                let cues = SwarmEngine.Cues(gestures: signal.takeGestures(), look: signal.currentLook, face: signal.currentFace,
                                            pitch: signal.pitch, stress: signal.stress, baseline: signal.baseline)
                engine.step(dt: dt, mode: signal.mode, level: signal.level, emotion: signal.currentEmotion,
                            music: music?.mix, musicCut: music?.cut ?? false, beat: music?.beat, cues: cues)
                draw(&ctx, size: size)
            } symbols: {
                GlowSprite(palette: palette).tag(0)
            }
        }
        .background(Color.black)
        .accessibilityLabel("OSKAR")
        .accessibilityValue(signal.mode.rawValue)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let scale = Float(min(size.width, size.height)) * 0.30
        let feel = engine.feel
        let pal = palette
        // Bei anderen Farben färbt die Emotion nur noch leicht um – sonst würde etwa Gold durch den blauen Filter grünlich
        let ft = pal.isOskar ? feel.tint : SIMD3<Float>(repeating: 1) - (SIMD3<Float>(repeating: 1) - feel.tint) * 0.4
        let tint = Color(red: Double(ft.x), green: Double(ft.y), blue: Double(ft.z))
        let (yaw, pitch) = engine.cameraAngles
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        let focal: Float = 3.0
        let think = engine.weight(.thinking)
        let speak = engine.weight(.speaking)

        // Zentraler Lichtkern – rückt leicht in Blickrichtung, atmet mit dem Körper
        let look = engine.gazeOnScreen
        let coreCenter = CGPoint(x: center.x + CGFloat(look.x * scale * 0.14),
                                 y: center.y - CGFloat((look.y * 0.14 + engine.bodyLift) * scale))
        let coreR = CGFloat(scale) * CGFloat((0.9 + engine.level * 0.4) * engine.bodyScaleFactor)
        let coreAlpha = (0.18 + Double(think) * 0.12 + Double(engine.level) * 0.2) * Double(feel.bright) * Double(1 + engine.glowBoost)
        let coreTint = Color(red: pal.core.r * Double(ft.x), green: pal.core.g * Double(ft.y), blue: pal.core.b * Double(ft.z))
        ctx.fill(Path(ellipseIn: CGRect(x: coreCenter.x - coreR, y: coreCenter.y - coreR, width: coreR * 2, height: coreR * 2)),
                 with: .radialGradient(Gradient(colors: [coreTint.opacity(coreAlpha), .clear]),
                                       center: coreCenter, startRadius: 0, endRadius: coreR))

        guard let sprite = ctx.resolveSymbol(id: 0) else { return }

        // Farbe: Ruhe = Tiefblau, Sprechen = Cyan, Denken = leicht violett; Emotion färbt über den Filter
        let coreColor = Color(red: min(1, pal.dot.r + Double(think) * 0.1), green: max(0, pal.dot.g - Double(think) * 0.1), blue: pal.dot.b)

        ctx.drawLayer { ctx in
        ctx.addFilter(.colorMultiply(tint))
        ctx.blendMode = .plusLighter
        for p in engine.particles {
            // Kamera-Rotation
            let x1 = p.pos.x * cy - p.pos.z * sy
            let z1 = p.pos.x * sy + p.pos.z * cy
            let y2 = p.pos.y * cp - z1 * sp
            let z2 = p.pos.y * sp + z1 * cp
            let persp = focal / (focal - z2)
            let sx = center.x + CGFloat(x1 * persp * scale)
            let syP = center.y - CGFloat(y2 * persp * scale)
            let depth = (z2 + 1.3) / 2.6 // 0 hinten … 1 vorne
            let b = max(0.05, min(1.6, p.brightness)) * (0.35 + 0.65 * depth)

            let glow = CGFloat((15 + 10 * speak) * persp * (0.6 + b * 0.5))
            ctx.opacity = Double(b) * 0.8
            ctx.draw(sprite, in: CGRect(x: sx - glow, y: syP - glow, width: glow * 2, height: glow * 2))

            let dot = CGFloat(1.1 * persp * (0.7 + b * 0.4))
            ctx.opacity = Double(min(1, b))
            ctx.fill(Path(ellipseIn: CGRect(x: sx - dot, y: syP - dot, width: dot * 2, height: dot * 2)), with: .color(coreColor))
        }
        }
    }
}

extension SwarmView {
    /// Farben der Wolke aus der Grundfarbe der Persona. OSKARs Blau nutzt exakt die ursprünglichen Werte.
    struct Palette {
        var inner, outer, core, dot: Persona.RGB
        var isOskar: Bool
        init(_ c: Persona.RGB) {
            isOskar = c == .oskar
            if isOskar {
                inner = .init(r: 0.6, g: 0.8, b: 1); outer = c
                core = .init(r: 0.33, g: 0.58, b: 1); dot = .init(r: 0.75, g: 0.9, b: 1)
            } else {
                inner = c.mix(.white, 0.55); outer = c
                core = c.mix(.white, 0.2); dot = c.mix(.white, 0.72)
            }
        }
    }

    var palette: Palette { Palette(engine.shownColor ?? signal.previewColor ?? signal.color) }
}

private struct GlowSprite: View {
    let palette: SwarmView.Palette
    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(red: palette.inner.r, green: palette.inner.g, blue: palette.inner.b).opacity(0.9),
                                          Color(red: palette.outer.r, green: palette.outer.g, blue: palette.outer.b).opacity(0.35),
                                          .clear],
                                 center: .center, startRadius: 0, endRadius: 32))
            .frame(width: 64, height: 64)
    }
}

#Preview("Schwarm – alle Modi") {
    SwarmPreview()
}

private struct SwarmPreview: View {
    @State private var mode: SwarmMode = .idle
    var body: some View {
        ZStack(alignment: .bottom) {
            SwarmView()
            Picker("Modus", selection: $mode) {
                ForEach(SwarmMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding()
            .onChange(of: mode) { _, m in SwarmSignal.shared.mode = m }
        }
        .preferredColorScheme(.dark)
    }
}
