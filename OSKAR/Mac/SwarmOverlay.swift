#if os(macOS)
import AppKit
import QuartzCore
import simd

/// Wie deutlich der Schwarm auf dem Bildschirm zu sehen ist.
enum SwarmStyle: String, CaseIterable, Identifiable {
    case full, subtle, off
    static let key = "swarmOverlayStyle"
    static var current: SwarmStyle { UserDefaults.standard.string(forKey: key).flatMap(SwarmStyle.init) ?? .full }
    var id: String { rawValue }
    var label: String {
        switch self {
        case .full: "Lebendig"
        case .subtle: "Dezent"
        case .off: "Aus"
        }
    }
}

/// Der Schwarm fliegt über den Bildschirm und tippt sichtbar auf das, was OSKAR anklickt. Nur Anzeige: Die Klicks selbst
/// machen weiter `MacUI` und `MacControl`. Das Fenster lässt jeden Klick durch und nimmt nie die Tastatur.
@MainActor
final class SwarmOverlay: NSObject {
    static let shared = SwarmOverlay()
    /// So lange wartet ein echter Klick höchstens darauf, dass der Schwarm ankommt.
    static let maxWait = 150

    static var enabled: Bool { SwarmStyle.current != .off }
    static var top: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private var panels: [OverlayPanel] = []
    private var link: CADisplayLink?
    private var pilot: SwarmPilot?
    private var body = SwarmOverlayBody()
    private var lastFrame: CFTimeInterval = 0
    private var lastOrder: CFTimeInterval = 0
    private var alpha: Float = 0
    private var working = false
    private var demo: Task<Void, Never>?
    private var mouse = NSEvent.mouseLocation
    private var userMouseAt = Date.distantPast
    private var jumps = 0
    private var tint = Persona.RGB.oskar
    private var tintAmount = 0.0

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SwarmOverlay.shared.close() }
        }
    }

    // MARK: Aufträge (globale Punkte, Ursprung oben links)

    /// Schon losfliegen, ohne zu warten.
    func anticipate(_ p: CGPoint) {
        guard show() else { return }
        lastOrder = CACurrentMediaTime()
        pilot?.fly(to: SIMD2(p.x, p.y))
    }

    /// Hinfliegen und höchstens `maxWait` ms auf die Ankunft warten.
    func reach(_ p: CGPoint) async throws {
        anticipate(p)
        guard pilot != nil else { return }
        try await MacUI.wait(upTo: Self.maxWait) { pilot?.isTouching(SIMD2(p.x, p.y)) ?? true }
    }

    /// Klick zeigen – sofort bzw. bei der Ankunft.
    func tap(at p: CGPoint, count: Int = 1) {
        guard show() else { return }
        lastOrder = CACurrentMediaTime()
        pilot?.tap(at: SIMD2(p.x, p.y), count: count)
    }

    /// Klick dort zeigen, wohin er gerade geflogen ist – falls das Element nach dem Klick schon verschwunden ist.
    func tapHere() {
        guard let p = pilot, p.goal == .target else { return }
        lastOrder = CACurrentMediaTime()
        pilot?.tap(at: p.destination)
    }

    /// An der Zeile entlangstreichen, während Text hineinläuft. Der Schwarm schwebt darüber, damit man mitlesen kann.
    func typing(at start: CGPoint, room: CGFloat, characters: Int, seconds: Double) {
        guard characters > 0, show() else { return }
        lastOrder = CACurrentMediaTime()
        let length = min(max(room, 8), max(16, CGFloat(characters) * 7))
        pilot?.sweep(from: SIMD2(start.x, start.y - 16), to: SIMD2(start.x + length, start.y - 16), duration: min(max(seconds, 0.35), 6))
    }

    /// In Scrollrichtung streichen: nach unten scrollen heißt, der Inhalt wandert nach oben.
    func scroll(at p: CGPoint, lines: Int) {
        guard lines != 0, show() else { return }
        lastOrder = CACurrentMediaTime()
        let d: Double = lines > 0 ? 55 : -55
        pilot?.sweep(from: SIMD2(p.x, p.y + d), to: SIMD2(p.x, p.y - d), duration: 0.3)
    }

    /// Waagerecht wischen (Seite zurück).
    func swipe(from a: CGPoint, to b: CGPoint) {
        guard show() else { return }
        lastOrder = CACurrentMediaTime()
        pilot?.sweep(from: SIMD2(a.x, a.y), to: SIMD2(b.x, b.y), duration: 0.35)
    }

    /// Taste gedrückt – nur, wenn der Schwarm schon unterwegs ist.
    func pulse() {
        guard pilot != nil else { return }
        lastOrder = CACurrentMediaTime()
        pilot?.pulse()
    }

    /// Beim Ziehen: dem Mauszeiger folgen.
    func carry(at p: CGPoint) {
        guard show() else { return }
        lastOrder = CACurrentMediaTime()
        pilot?.carry(at: SIMD2(p.x, p.y))
    }

    func release() { pilot?.release() }

    /// Rückfrage offen: links neben dem Fenster warten (AppKit-Rahmen). Nur, wenn der Schwarm schon unterwegs ist.
    func ask(near f: CGRect) {
        guard pilot != nil else { return }
        lastOrder = CACurrentMediaTime()
        pilot?.ask(at: SIMD2(f.minX - 40, Self.top - f.maxY + 40))
    }

    func answered() {
        lastOrder = CACurrentMediaTime()
        pilot?.answered()
    }

    /// Ein Schritt ist gescheitert.
    func stumble() { pilot?.stumble() }

    /// Vom Eckfenster gemeldet: Arbeitet OSKAR gerade? Danach zeigt der Schwarm kurz das Ergebnis und fliegt heim.
    func setWorking(_ on: Bool, success: Bool? = nil) {
        if working, !on {
            pilot?.finish(success: success, home: home)
            OskarBrowser.shared.leaveStage()
        }
        working = on
    }

    var isWorking: Bool { working }

    /// Vorführung aus den Einstellungen: fliegt und tippt, klickt aber nichts an.
    func demonstrate() {
        demo?.cancel()
        guard let area = NSScreen.main?.visibleFrame else { return }
        let top = Self.top
        demo = Task { [weak self] in
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: area.minX + area.width * x, y: top - area.maxY + area.height * y) }
            func pause(_ ms: Int) async -> Bool { (try? await Task.sleep(for: .milliseconds(ms))) != nil }
            self?.tap(at: at(0.25, 0.3))
            guard await pause(1100) else { return }
            self?.typing(at: at(0.55, 0.28), room: 260, characters: 34, seconds: 1.2)
            guard await pause(1900) else { return }
            self?.scroll(at: at(0.7, 0.6), lines: 5)
            guard await pause(1100) else { return }
            let a = at(0.6, 0.7), b = at(0.3, 0.55)
            self?.anticipate(a)
            guard await pause(350) else { return }
            for i in 0...50 {
                let u = Double(i) / 50, e = u * u * (3 - 2 * u)
                self?.carry(at: CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e))
                guard await pause(16) else { self?.release(); return }
            }
            self?.release()
            guard await pause(900), let self else { return }
            self.pilot?.finish(success: true, home: self.home)
        }
    }

    // MARK: Fenster

    /// Schwarm im Eckfenster, sonst die Mitte unten.
    private var home: SIMD2<Double> {
        if let c = ControlPanel.shared.orbCenter { return SIMD2(c.x, Self.top - c.y) }
        let f = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        return SIMD2(f.midX, Self.top - f.minY - 40)
    }

    private func show() -> Bool {
        guard Self.enabled, let renderer = SwarmOverlayRenderer.shared else { close(); return false }
        if !panels.isEmpty { return true }
        panels = NSScreen.screens.map { OverlayPanel(screen: $0, device: renderer.device) }
        guard let first = panels.first?.contentView else { return false }
        panels.forEach { $0.orderFrontRegardless() }
        pilot = SwarmPilot(at: home)
        pilot?.still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        jumps = 0
        tintAmount = 0
        alpha = 0
        ControlPanel.shared.swarmOut = true
        lastFrame = 0
        lastOrder = CACurrentMediaTime()
        let l = first.displayLink(target: self, selector: #selector(frame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        return true
    }

    /// Alles freigeben – im Leerlauf kostet der Schwarm nichts.
    private func close() {
        link?.invalidate(); link = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        pilot = nil
        if ControlPanel.shared.swarmOut { ControlPanel.shared.swarmOut = false }
    }

    @objc private func frame(_ l: CADisplayLink) {
        guard var p = pilot, let renderer = SwarmOverlayRenderer.shared else { return close() }
        let dt = lastFrame == 0 ? 1.0 / 60 : l.timestamp - lastFrame
        lastFrame = l.timestamp
        // Einzelner Klick außerhalb einer Aufgabe oder langes Nachdenken: nicht ewig stehen bleiben
        if p.goal != .home, p.goal != .ask, p.goal != .carry, CACurrentMediaTime() - lastOrder > (working ? 20 : 8) { p.goHome(to: home) }
        p.step(dt: dt)
        pilot = p
        let signal = SwarmSignal.shared
        body.step(dt: dt, pilot: p, mode: signal.mode, level: signal.level)

        // Daheim angekommen: Der kleine Schwarm im Eckfenster übernimmt
        if p.isHome, ControlPanel.shared.swarmOut { ControlPanel.shared.swarmOut = false }
        if !p.isHome, !ControlPanel.shared.swarmOut { ControlPanel.shared.swarmOut = true }
        if p.jumps != jumps { jumps = p.jumps; alpha = 0 }
        let subtle = SwarmStyle.current == .subtle
        let wanted: Float = p.isHome ? 0 : (userIsNear(p) ? 0.25 : 1) * (subtle ? 0.6 : 1)
        alpha += (wanted - alpha) * Float(1 - exp(-dt * (p.isHome ? 10 : 14)))
        if p.isHome, alpha < 0.02 { return close() }

        let moodColor: Persona.RGB? = switch p.mood {
        case .calm: nil
        case .asking: Persona.RGB(r: 1, g: 0.58, b: 0.16)
        case .good: Persona.RGB(r: 0.2, g: 0.88, b: 0.62)
        case .bad: Persona.RGB(r: 1, g: 0.36, b: 0.32)
        }
        if let moodColor { tint = moodColor }
        tintAmount += ((moodColor == nil ? 0 : 0.75) - tintAmount) * (1 - exp(-dt * 7))
        let dots = body.dots(pilot: p, color: signal.color.mix(tint, tintAmount), alpha: alpha, scale: subtle ? 0.72 : 1)
        for panel in panels { panel.draw(dots, renderer: renderer, top: Self.top) }
    }

    /// Der Nutzer greift selbst zur Maus und kommt dem Schwarm nahe → zurückhalten.
    private func userIsNear(_ p: SwarmPilot) -> Bool {
        let m = NSEvent.mouseLocation
        if hypot(m.x - mouse.x, m.y - mouse.y) > 1 {
            mouse = m
            if Date().timeIntervalSince(SyntheticInput.lastPosted ?? .distantPast) > 0.4 { userMouseAt = Date() }
        }
        return Date().timeIntervalSince(userMouseAt) < 1.2 && hypot(m.x - p.position.x, Self.top - m.y - p.position.y) < 90
    }

    /// Fensternummern des Schwarms – beim Nachsehen, was unter einem Punkt liegt, zu überspringen.
    var windowNumbers: Set<Int> { Set(panels.map(\.windowNumber)) }
}

private final class OverlayPanel: NSPanel {
    private let metal = CAMetalLayer()
    private var empty = false

    init(screen: NSScreen, device: MTLDevice) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // Knapp unter dem Eckfenster und den Rückfragen
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        setAccessibilityElement(false)

        let view = SilentView(frame: NSRect(origin: .zero, size: screen.frame.size))
        // Weiche Punkte brauchen keine volle Auflösung: große Bildschirme auf ~4 Mio. Pixel begrenzen
        let area = screen.frame.width * screen.frame.height
        let scale = min(screen.backingScaleFactor, max(1, sqrt(4_000_000 / max(area, 1))))
        metal.device = device
        metal.pixelFormat = SwarmOverlayRenderer.format
        metal.isOpaque = false
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
        view.layer = metal
        view.wantsLayer = true
        contentView = view
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }

    func draw(_ dots: [SwarmOverlayRenderer.Dot], renderer: SwarmOverlayRenderer, top: CGFloat) {
        let origin = SIMD2(Float(frame.minX), Float(top - frame.maxY)), size = SIMD2(Float(frame.width), Float(frame.height))
        let mine = dots.compactMap { d -> SwarmOverlayRenderer.Dot? in
            var d = d
            d.center -= origin
            let r = d.radius
            return d.center.x > -r && d.center.y > -r && d.center.x < size.x + r && d.center.y < size.y + r ? d : nil
        }
        // Leere Bildschirme nur einmal leeren
        if mine.isEmpty, empty { return }
        guard let drawable = metal.nextDrawable() else { return }
        empty = mine.isEmpty
        renderer.draw(mine, size: size, into: drawable.texture, present: drawable)
    }

    /// Für die Bedienungshilfen unsichtbar – sonst fände die Sicherheitsprüfung den Schwarm statt des Knopfs darunter.
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }

    private final class SilentView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
    }
}
#endif
