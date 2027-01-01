import SwiftUI
import simd

/// OSKARs Gestalt: ein Schwarm blau glühender Kügelchen, perspektivisch projiziert
/// und additiv geblendet, damit sich überlagernde Partikel zu Licht verdichten.
struct SwarmView: View {
    var signal: SwarmSignal = .shared
    /// Die Engine (560 Partikel) nur einmal bauen: `@State var engine = SwarmEngine()` würde sie bei jedem Neuaufbau
    /// der Elternansicht neu erzeugen und gleich wieder verwerfen – z. B. bei jeder Reglerbewegung.
    /// Kleine Vorschau (Einstellungen): wenige Partikel, 24 Bilder/s, verbraucht keine Gesten und keinen Pegel –
    /// und der große Schwarm dahinter pausiert so lange.
    var preview = false
    /// Winzig und ohne Hintergrund (Eckfenster der Computersteuerung): läuft neben dem großen Schwarm her, zeigt dieselben
    /// Zustände und Figuren, nimmt ihm aber weder Gesten noch Pegel weg. Wenige Partikel, 30 Bilder/s.
    var compact = false
    @MainActor private static var lastMainFrame = Date.distantPast
    @State private var box = EngineBox()
    /// Große Ansicht: Läuft gerade eine Vorschau, pausiert sie ganz (sie ist ohnehin verdeckt).
    @State private var throttled = SwarmView.previews > 0
    private var engine: SwarmEngine { box.engine(preview ? 120 : compact ? 200 : 560, dust: preview || compact ? 0 : EngineBox.dust) }

    @MainActor static var previews = 0 {
        didSet { NotificationCenter.default.post(name: .swarmPreviewsChanged, object: nil) }
    }

    private var interval: Double { preview ? 1.0 / 24 : compact ? 1.0 / 30 : 0 }

    var body: some View {
        TimelineView(.animation(minimumInterval: interval == 0 ? nil : interval, paused: !preview && !compact && throttled)) { timeline in
            Canvas(rendersAsynchronously: false) { ctx, size in
                let now = timeline.date
                let dt = engine.lastFrame.map { now.timeIntervalSince($0) } ?? 1.0 / 60
                engine.lastFrame = now
                // Persona-Farbe sanft überblenden (rastet am Ende exakt ein, damit OSKARs Blau unverändert bleibt)
                let target = signal.previewColor ?? signal.workColor ?? signal.color
                let cur = engine.shownColor ?? target
                let held = signal.holdsColor
                let next = held ? cur : cur.mix(target, min(1, dt * 2.5))
                engine.shownColor = abs(next.r - target.r) + abs(next.g - target.g) + abs(next.b - target.b) < 0.003 ? target : next

                // Pegel klingt von selbst ab (Wort-Impulse beim Sprechen) – während einer Vorschau pausiert die große Ansicht,
                // dann übernimmt die Vorschau das (nie beide zugleich, sonst klänge er doppelt so schnell ab)
                // Der kleine Schwarm im Eckfenster nur, wenn der große gerade nicht läuft (verdeckt, minimiert)
                if !compact || now.timeIntervalSince(Self.lastMainFrame) > 0.5 { signal.level *= Float(exp(-dt * 3)) }
                if !compact, !preview { Self.lastMainFrame = now }
                // Abschnitt des laufenden Songs (kann an einem Drop kurz einen Gefühls-Akzent setzen → vor der Emotion lesen)
                var heard = compact || preview ? nil : signal.danceFrame()
                heard?.titled = signal.musicTimeline != nil
                let music = compact ? nil : signal.musicFrame(heard: heard)
                var cues = SwarmEngine.Cues(gestures: preview || compact ? [] : signal.takeGestures(), look: signal.currentLook, face: signal.currentFace,
                                            pitch: signal.pitch, stress: signal.stress, baseline: signal.baseline)
                if heard?.titled == true { heard?.mood = music?.mix }
                cues.dance = heard
                cues.danceOptions = signal.danceOptions
                cues.liveliness = signal.liveliness
                // Figuren, Gewissheit und Fortfliegen zeigt nur der große Schwarm – die Vorschau bleibt eine ruhige Kugel
                if !preview {
                    cues.now = Date()
                    cues.figure = signal.currentFigure(at: cues.now)
                    cues.calm = signal.calmWork
                    if !compact { cues.presses = signal.takePresses() }
                    cues.turnedAt = signal.turnedAt
                    cues.certainty = signal.certainty(at: cues.now)
                    if !compact { cues.presence = signal.currentPresence(at: cues.now) } else {
                        switch cues.figure { case .work, .form: cues.figure = nil; default: break }
                    }
                    if !compact {
                        cues.host = SwarmBoard.shared.step(dt: dt, canvas: CGRect(origin: signal.canvas.origin, size: size), unit: max(1, Float(min(size.width, size.height)) * 0.30),
                                                           tone: Palette(held ? cur : target).inner, speaking: signal.mode != .idle)
                        // An der Tafel zeigt er dort, was zu zeigen ist
                        if cues.host != nil { cues.figure = nil }
                        engine.stepSeat(dt: dt, to: signal.seatTarget)
                    }
                    let unit = max(1, Float(min(size.width, size.height)) * 0.30 * engine.seat.z)
                    engine.viewExtent = SIMD2(Float(size.width), Float(size.height)) / (2 * unit)
                }
                engine.step(dt: dt, mode: signal.mode, level: signal.level, emotion: signal.currentEmotion,
                            music: music?.mix, musicCut: music?.cut ?? false, beat: music?.beat, cues: cues)
                if !preview, !compact { for s in engine.takeStarts() { signal.onWork?(s) } }
                var lights: [SwarmSparks.Light] = []
                if !preview, !compact {
                    for r in signal.takeSparks() { box.sparks.add(r) }
                    lights = box.sparks.step(dt: Float(min(dt, 0.05)), home: SIMD2(Float(size.width) * engine.seat.x, Float(size.height) * engine.seat.y),
                                             radius: Float(min(size.width, size.height)) * 0.30 * engine.seat.z)
                }
                draw(&ctx, size: size, sparks: lights)
                #if os(macOS)
                if !preview, !compact { box.lights.draw(engine, base: palette, second: secondPalette, size: size) }
                #endif
            } symbols: {
                GlowSprite(palette: palette).tag(0)
                GlowSprite(palette: secondPalette).tag(1)
            }
        }
        #if os(macOS)
        .overlay { if !preview, !compact { DanceLights(view: box.lights).allowsHitTesting(false) } }
        #endif
        .background(compact ? Color.clear : Color.black)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if !preview, !compact { signal.canvas = $0 } }
        .onAppear { if preview { SwarmView.previews += 1 } }
        .onDisappear { if preview { SwarmView.previews = max(0, SwarmView.previews - 1) } }
        .onReceive(NotificationCenter.default.publisher(for: .swarmPreviewsChanged)) { _ in
            if !preview { throttled = SwarmView.previews > 0 }
        }
        .accessibilityLabel("OSKAR")
        .accessibilityValue(signal.mode.rawValue)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, sparks: [SwarmSparks.Light]) {
        // Neben einem Werk sitzt er klein an seinem Platz
        let seat = engine.seat
        let center = CGPoint(x: size.width * CGFloat(seat.x), y: size.height * CGFloat(seat.y))
        let scale = Float(min(size.width, size.height)) * 0.30 * seat.z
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
        // Steht eine Figur, werden Lichtkern und Glühen kleiner, damit die Linien klar bleiben
        let host = engine.hostAmount
        let figure = max(engine.figureAmount, host)
        let fineGlow = compact ? 2.6 : min(15, max(5, scale * 0.075))
        // Glühen und Punkte sind für die große Ansicht bemessen
        let shrink: Float = compact ? 0.3 : 0.25 + 0.75 * seat.z
        let veil = Double(engine.veil)
        let visible = CGRect(origin: .zero, size: size)

        // Zentraler Lichtkern – rückt leicht in Blickrichtung, atmet mit dem Körper
        let look = engine.gazeOnScreen
        let coreCenter = CGPoint(x: center.x + CGFloat((look.x * 0.14 + engine.danceShift.x + engine.lifeShift.x) * scale),
                                 y: center.y - CGFloat((look.y * 0.14 + engine.bodyLift + engine.danceShift.y + engine.lifeShift.y) * scale))
        let coreR = CGFloat(scale) * CGFloat((0.9 + engine.level * 0.4) * engine.bodyScaleFactor * engine.dance.coreSize)
        let coreAlpha = (0.18 + Double(think) * 0.12 + Double(engine.level) * 0.2) * Double(feel.bright) * Double(1 + engine.glowBoost + engine.dance.shine)
            * Double((1 - 0.65 * figure) * (1 - 0.8 * host) * (0.7 + 0.3 * engine.certainty) * engine.presence)
        let coreTint = Color(red: pal.core.r * Double(ft.x), green: pal.core.g * Double(ft.y), blue: pal.core.b * Double(ft.z))
        ctx.fill(Path(ellipseIn: CGRect(x: coreCenter.x - coreR, y: coreCenter.y - coreR, width: coreR * 2, height: coreR * 2)),
                 with: .radialGradient(Gradient(colors: [coreTint.opacity(coreAlpha), .clear]),
                                       center: coreCenter, startRadius: 0, endRadius: coreR))

        guard let sprite = ctx.resolveSymbol(id: 0) else { return }
        // Beim Tanzen trägt jeder zweite Punkt die Farbe der Song-Stimmung
        let dance = engine.dance.visible, second = signal.danceOptions.colors && dance > 0.01 ? ctx.resolveSymbol(id: 1) : nil
        let secondDot = secondPalette.dot, dotShare = Double(dance)
        let secondColor = Color(red: pal.dot.r + (secondDot.r - pal.dot.r) * dotShare, green: pal.dot.g + (secondDot.g - pal.dot.g) * dotShare, blue: pal.dot.b + (secondDot.b - pal.dot.b) * dotShare)

        // Farbe: Ruhe = Tiefblau, Sprechen = Cyan, Denken = leicht violett; Emotion färbt über den Filter
        let coreColor = Color(red: min(1, pal.dot.r + Double(think) * 0.1), green: max(0, pal.dot.g - Double(think) * 0.1), blue: pal.dot.b)

        ctx.drawLayer { ctx in
        ctx.addFilter(.colorMultiply(tint))
        ctx.blendMode = .plusLighter
        for (i, p) in engine.particles.enumerated() {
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

            let wide = (15 + 10 * speak - 4 * dance) * shrink
            let glow = CGFloat((wide + (fineGlow - wide) * figure) * persp * (0.6 + b * 0.5))
            // Aus dem Bild geflogen → nichts zu zeichnen
            guard visible.insetBy(dx: -glow, dy: -glow).contains(CGPoint(x: sx, y: syP)) else { continue }
            let place = CGRect(x: sx - glow, y: syP - glow, width: glow * 2, height: glow * 2)
            let other = second != nil && i % 2 == 1
            if other, let second {
                ctx.opacity = Double(b) * 0.8 * veil * Double(dance)
                ctx.draw(second, in: place)
            }
            if !other || dance < 0.99 {
                ctx.opacity = Double(b) * 0.8 * veil * (other ? Double(1 - dance) : 1)
                ctx.draw(sprite, in: place)
            }

            let dot = CGFloat((compact ? 0.62 : 0.55 + 0.55 * seat.z) * persp * (0.7 + b * 0.4))
            ctx.opacity = Double(min(1, b)) * veil
            ctx.fill(Path(ellipseIn: CGRect(x: sx - dot, y: syP - dot, width: dot * 2, height: dot * 2)), with: .color(other ? secondColor : coreColor))
        }
        if !compact, !preview { SwarmBoard.shared.draw(&ctx, sprite: sprite, level: engine.level) }
        for s in sparks {
            let glow = CGFloat(9 * s.size), dot = CGFloat(1.3 * s.size), x = CGFloat(s.at.x), y = CGFloat(s.at.y)
            ctx.opacity = Double(s.bright)
            ctx.draw(sprite, in: CGRect(x: x - glow, y: y - glow, width: glow * 2, height: glow * 2))
            ctx.fill(Path(ellipseIn: CGRect(x: x - dot, y: y - dot, width: dot * 2, height: dot * 2)), with: .color(coreColor))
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

    var palette: Palette { Palette(engine.shownColor ?? signal.previewColor ?? signal.workColor ?? signal.color) }
    var secondPalette: Palette { signal.danceOptions.colors ? Palette(engine.dance.accent) : palette }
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


private final class EngineBox {
    /// Feine Punkte, die beim Tanzen dazukommen (nur auf dem Mac, dort hört OSKAR mit).
    #if os(macOS)
    static let dust = 1500
    @MainActor lazy var lights = DanceLightsView()
    #else
    static let dust = 0
    #endif
    var sparks = SwarmSparks()
    private var made: SwarmEngine?
    func engine(_ count: Int, dust: Int) -> SwarmEngine {
        if let made { return made }
        let e = SwarmEngine(count: count, dust: dust)
        made = e
        return e
    }
}

extension Notification.Name {
    static let swarmPreviewsChanged = Notification.Name("OSKAR.swarmPreviewsChanged")
}

/// Schwarm in einer eigenen Hosting-Ansicht: Seine 24–60 Bilder pro Sekunde laufen dann in einem eigenen SwiftUI-Graphen
/// und stoßen nicht bei jedem Bild die ganze umgebende Seite neu an (Formulare, Texte, Regler) – sonst ruckelt etwa
/// die Persönlichkeits-Seite samt Scrollen.
struct IsolatedSwarmView: View {
    var preview = false
    var compact = false
    var body: some View {
        IsolatedHost(preview: preview, compact: compact)
    }
}

#if os(macOS)
private struct IsolatedHost: NSViewRepresentable {
    let preview: Bool
    let compact: Bool
    func makeNSView(context: Context) -> NSHostingView<SwarmView> {
        let v = NSHostingView(rootView: SwarmView(preview: preview, compact: compact))
        v.sizingOptions = []
        return v
    }
    func updateNSView(_ nsView: NSHostingView<SwarmView>, context: Context) {}
}
#else
private struct IsolatedHost: UIViewControllerRepresentable {
    let preview: Bool
    let compact: Bool
    func makeUIViewController(context: Context) -> UIHostingController<SwarmView> {
        let c = UIHostingController(rootView: SwarmView(preview: preview, compact: compact))
        c.view.backgroundColor = .clear
        c.sizingOptions = []
        return c
    }
    func updateUIViewController(_ c: UIHostingController<SwarmView>, context: Context) {}
}
#endif
