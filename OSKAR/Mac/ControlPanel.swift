#if os(macOS)
import AppKit
import Observation
import SwiftUI

/// Wo das kleine Fenster während der Computersteuerung erscheint.
enum ControlCorner: String, CaseIterable, Identifiable {
    case bottomRight, bottomLeft, topRight, topLeft, off
    static let key = "controlPanelCorner"
    static var current: ControlCorner { UserDefaults.standard.string(forKey: key).flatMap(ControlCorner.init) ?? .bottomRight }

    var id: String { rawValue }
    var label: String {
        switch self {
        case .bottomRight: "Unten rechts"
        case .bottomLeft: "Unten links"
        case .topRight: "Oben rechts"
        case .topLeft: "Oben links"
        case .off: "Nicht anzeigen"
        }
    }

    func origin(size: CGSize, in area: CGRect, margin: CGFloat = 4) -> CGPoint {
        CGPoint(x: self == .bottomLeft || self == .topLeft ? area.minX + margin : area.maxX - size.width - margin,
                y: self == .topLeft || self == .topRight ? area.maxY - size.height - margin : area.minY + margin)
    }
}

/// Was im Eckfenster steht.
struct ControlInfo: Equatable {
    enum Phase { case working, asking, done }
    var phase: Phase
    var icon: String
    var title: String
    var detail: String
    /// Wievielter Schritt, und seit wann.
    var step = 0
    var since: Date?

    static let preview = ControlInfo(phase: .working, icon: "cursorarrow.click.2", title: "Safari", detail: "So sieht die Steuerung aus", step: 4, since: Date())

    /// Werkzeuge, die etwas am Mac tun oder darin nachsehen. OSKARs eigener Browser, Kalender usw. zählen nicht.
    static func controls(_ tool: String) -> Bool {
        tool.hasPrefix("mac_") || ["open_app", "run_shortcut", "send_message", "whatsapp_react", "replace_pointed_text", "iphone"].contains(tool)
    }

    /// Stand der laufenden Anfrage aus dem Chat. nil = keine Computersteuerung.
    static func from(_ lines: [ChatLine], asking: Bool) -> ControlInfo? {
        let turn = lines[(lines.lastIndex { $0.role == .user }.map { $0 + 1 } ?? 0)...]
        let steps = turn.compactMap(\.step)
        guard steps.contains(where: { controls($0.name) }), let step = steps.last else { return nil }
        let since = steps.first?.started
        if asking { return .init(phase: .asking, icon: "hand.raised.fill", title: "OSKAR fragt nach", detail: "Wartet auf deine Antwort", step: steps.count, since: since) }
        if let last = turn.last, last.role == .oskar {
            return .init(phase: .done, icon: "checkmark.circle.fill", title: "OSKAR ist fertig",
                         detail: ToolStepInfo.clip(EmotionText(last.text).plain, 90), step: steps.count)
        }
        let i = ToolStepInfo(step)
        // Getipptes nicht groß auf den Bildschirm schreiben – es steht im Chat
        let typed = step.name == "mac_type" || (step.name == "mac_ui" && step.input["action"]?.string == "set_text") || step.name == "send_message"
        return .init(phase: .working, icon: i.icon, title: i.title,
                     // Elementnummern („[12]“) sagen nur dem Modell etwas
                     detail: typed ? "schreibt Text" : i.detail.replacingOccurrences(of: #"( · )?\[\d+\]"#, with: "", options: .regularExpression),
                     step: steps.count, since: since)
    }
}

/// Zeigt in einer Bildschirmecke, was OSKAR am Mac gerade tut, solange eine andere App vorne ist.
@MainActor
@Observable
final class ControlPanel {
    static let shared = ControlPanel()

    private(set) var info: ControlInfo?
    /// Der Schwarm ist gerade auf dem Bildschirm unterwegs – im Eckfenster bleibt nur sein leerer Platz.
    var swarmOut = false
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var panel: ControlPanelWindow?
    @ObservationIgnored private var working = false
    @ObservationIgnored private var hide: Task<Void, Never>?
    @ObservationIgnored private var letThrough: Task<Void, Never>?

    private init() {}

    func start(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ControlPanel.shared.refresh() }
            }
        }
        watch()
    }

    /// Meldet sich bei jeder Änderung im Ablauf, statt dauernd nachzusehen.
    private func watch() {
        let now = withObservationTracking { read() } onChange: {
            Task { @MainActor in ControlPanel.shared.watch() }
        }
        apply(now)
    }

    private func refresh() { apply(read()) }

    private func read() -> ControlInfo? {
        guard let model else { return nil }
        let asking = ConfirmGate.shared.current != nil
        if let name = Demonstrator.shared.playing {
            return asking ? .init(phase: .asking, icon: "hand.raised.fill", title: "OSKAR fragt nach", detail: "Wartet auf deine Antwort")
                : .init(phase: .working, icon: "play.circle", title: "Ablauf läuft", detail: ToolStepInfo.clip(name, 60))
        }
        return model.isBusy ? ControlInfo.from(model.lines, asking: asking) : nil
    }

    private func apply(_ now: ControlInfo?) {
        defer {
            // Auch OSKARs eigener Browser zählt, der hier kein Statusfenster bekommt
            let busy = Demonstrator.shared.playing != nil || model?.isBusy == true
            SwarmOverlay.shared.setWorking(busy && now?.phase != .done, success: ToolBox.taskResult?.success)
        }
        guard ControlCorner.current != .off, !NSApp.isActive else {
            working = now != nil
            return close()
        }
        if let now {
            working = true
            hide?.cancel(); hide = nil
            show(now)
        } else if working {
            // Eben zu Ende: Ergebnis kurz stehen lassen, denn der Nutzer schaut gerade woanders hin
            working = false
            var last = info ?? .init(phase: .done, icon: "", title: "", detail: "")
            if last.phase != .done {
                last = model?.lines.last.map { $0.role == .oskar ? ToolStepInfo.clip(EmotionText($0.text).plain, 90) : $0.text }
                    .map { .init(phase: .done, icon: "circle.dashed", title: "OSKAR hat aufgehört", detail: ToolStepInfo.clip($0, 90)) } ?? last
            }
            show(last)
            closeSoon(4)
        }
    }

    private func show(_ i: ControlInfo) {
        if info != i { info = i }
        let p = panel ?? ControlPanelWindow()
        panel = p
        guard !p.isVisible else { return }
        p.place(ControlCorner.current)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; p.animator().alphaValue = 1 }
    }

    private func close() {
        hide?.cancel(); hide = nil
        if let p = panel {
            // Sanft ausblenden; der Inhalt samt Schwarm geht danach mit dem Fenster weg
            p.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil); p.contentView = nil })
        }
        panel = nil
        info = nil
    }

    private func closeSoon(_ seconds: Double) {
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.close() }
        }
    }

    /// Mitte des kleinen Schwarms (Ursprung unten links) – von dort startet der fliegende Schwarm.
    var orbCenter: CGPoint? {
        guard let f = panel?.frame, panel?.isVisible == true else { return nil }
        return CGPoint(x: f.minX + 62, y: f.midY)
    }

    /// Ecke in den Einstellungen gewählt: dort kurz zeigen.
    func demonstrate() {
        close()
        guard ControlCorner.current != .off else { return }
        show(.preview)
        closeSoon(2.5)
    }

    func stop() {
        if Demonstrator.shared.playing != nil { Demonstrator.shared.stopPlayback = true }
        model?.cancelThinking()
    }

    func openApp() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { !($0 is NSPanel) && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }

    /// OSKAR klickt oder scrollt gleich selbst an dieser Stelle (Ursprung oben links): Liegt das Fenster darüber, den
    /// Klick durchlassen – sonst träfe er womöglich „Stopp“ statt der App darunter.
    func makeWay(for p: CGPoint) {
        guard let panel, panel.isVisible, let top = NSScreen.screens.first?.frame.maxY,
              panel.frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: p.x, y: top - p.y)) else { return }
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.25
        CATransaction.flush()
        usleep(40_000) // bis der Fensterserver es weiß
        letThrough?.cancel()
        letThrough = Task { [weak panel] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            panel?.ignoresMouseEvents = false
            panel?.alphaValue = 1
        }
    }
}

struct ControlPanelView: View {
    static let size = CGSize(width: 364, height: 124)
    private static let orb: CGFloat = 100
    private static let bar = CGSize(width: 290, height: 72)
    let info: ControlInfo
    var stop: () -> Void = {}
    var open: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var calm

    private var tint: Color {
        if info.phase == .asking { return .orange }
        // Farbe der Persona, aufgehellt, damit auch dunkles Blau als Linie leuchtet
        let c = SwarmSignal.shared.color.mix(.white, 0.35)
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            glass.padding(.leading, 44)
            orbView
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(calm ? nil : .easeOut(duration: 0.25), value: info)
    }

    // MARK: Schwarm

    private var orbView: some View {
        Button(action: open) {
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.11), Color(red: 0.01, green: 0.015, blue: 0.035)],
                                             center: .center, startRadius: 0, endRadius: Self.orb / 2))
                    .shadow(color: tint.opacity(0.45), radius: 8)
                IsolatedSwarmView(compact: true)
                    .frame(width: Self.orb, height: Self.orb)
                    .clipShape(Circle())
                    .scaleEffect(ControlPanel.shared.swarmOut ? 0.5 : 1)
                    .opacity(ControlPanel.shared.swarmOut ? 0 : 1)
                    .animation(.easeOut(duration: 0.22), value: ControlPanel.shared.swarmOut)
                    .allowsHitTesting(false)
                OrbitRing(tint: tint, running: info.phase != .done && !calm).allowsHitTesting(false)
            }
            .frame(width: Self.orb, height: Self.orb)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("OSKAR öffnen")
        .accessibilityLabel("OSKAR öffnen")
    }

    // MARK: Anzeige

    private var glass: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 36, bottomLeadingRadius: 36, bottomTrailingRadius: 10, topTrailingRadius: 24, style: .continuous)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(status).foregroundStyle(tint)
                    if let since = info.since, info.phase != .done {
                        Text(since, style: .timer).foregroundStyle(.white.opacity(0.45))
                    }
                }
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                Text(info.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(info.detail.isEmpty ? "arbeitet" : info.detail)
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.72))
                    .lineLimit(info.phase == .done ? 2 : 1)
                    .contentTransition(.opacity)
                if info.phase != .done { steps }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if info.phase != .done {
                Button(action: stop) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(.white)
                        .frame(width: 10, height: 10)
                        .frame(width: 32, height: 32)
                        .background(tint.opacity(0.14), in: Circle())
                        .overlay(Circle().strokeBorder(tint.opacity(0.7), lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Stoppen")
                .accessibilityLabel("OSKAR stoppen")
            }
        }
        .padding(.leading, 68)
        .padding(.trailing, 14)
        .frame(width: Self.bar.width, height: Self.bar.height)
        .background {
            shape.fill(Color(red: 0.035, green: 0.05, blue: 0.09).opacity(0.93))
                .overlay(shape.fill(LinearGradient(colors: [tint.opacity(0.22), .clear], startPoint: .leading, endPoint: .center)))
                .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
        }
        // Die Kante leuchtet am Schwarm und verliert sich nach außen
        .overlay(shape.strokeBorder(LinearGradient(colors: [tint, tint.opacity(0.35), tint.opacity(0.12), tint.opacity(0.55)],
                                                   startPoint: .leading, endPoint: .trailing), lineWidth: 1))
        .contentShape(shape)
        .onTapGesture(perform: open)
    }

    private var status: String {
        switch info.phase {
        case .working: info.step > 0 ? "SCHRITT \(info.step)" : "AKTIV"
        case .asking: "RÜCKFRAGE"
        case .done: "ABGESCHLOSSEN"
        }
    }

    /// Ein Strich je Schritt, der aktuelle leuchtet. Wie viele es werden, weiß vorher niemand – deshalb kein Fortschrittsbalken.
    private var steps: some View {
        let n = min(max(info.step, 1), 12)
        return HStack(spacing: 3) {
            ForEach(0..<n, id: \.self) { i in
                Capsule().fill(i == n - 1 ? tint : tint.opacity(0.35))
                    .frame(width: i == n - 1 ? 16 : 8, height: 2)
                    .shadow(color: i == n - 1 ? tint : .clear, radius: 2)
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// Feine Segmente um den Schwarm. Die Drehung macht Core Animation allein, ohne dass die App dafür Bilder rechnet.
private struct OrbitRing: NSViewRepresentable {
    let tint: Color
    let running: Bool

    func makeNSView(context: Context) -> RingView { RingView() }
    func updateNSView(_ v: RingView, context: Context) { v.set(NSColor(tint).cgColor, running: running) }

    final class RingView: NSView {
        private let outer = CAShapeLayer(), inner = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for l in [outer, inner] {
                l.fillColor = nil
                l.lineCap = .round
                layer?.addSublayer(l)
            }
            outer.lineWidth = 1.5
            inner.lineWidth = 0.75
        }
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (l, inset) in [(outer, 2.0), (inner, 6.0)] {
                l.bounds = bounds
                l.position = CGPoint(x: bounds.midX, y: bounds.midY)
                let r = max(1, bounds.width / 2 - inset), path = CGMutablePath()
                let arcs: [(Double, Double)] = l === outer ? [(0, 95), (110, 118), (133, 230), (245, 253), (268, 340)] : [(20, 60), (200, 290)]
                for (a, b) in arcs {
                    path.move(to: CGPoint(x: bounds.midX + r * cos(a * .pi / 180), y: bounds.midY + r * sin(a * .pi / 180)))
                    path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: r, startAngle: a * .pi / 180, endAngle: b * .pi / 180, clockwise: false)
                }
                l.path = path
            }
            CATransaction.commit()
        }

        func set(_ color: CGColor, running: Bool) {
            outer.strokeColor = color
            inner.strokeColor = color.copy(alpha: 0.5)
            guard running != (outer.animation(forKey: "spin") != nil) else { return }
            for (l, seconds, way) in [(outer, 14.0, -1.0), (inner, 9.0, 1.0)] {
                if !running { l.removeAnimation(forKey: "spin"); continue }
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = 0
                a.toValue = way * 2 * Double.pi
                a.duration = seconds
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                l.add(a, forKey: "spin")
            }
        }
    }
}

private struct ControlPanelRoot: View {
    @State private var panel = ControlPanel.shared
    var body: some View {
        if let info = panel.info { ControlPanelView(info: info, stop: panel.stop, open: panel.openApp) }
    }
}

/// Nimmt der bedienten App nie die Tastatur weg.
private final class ControlPanelWindow: NSPanel {
    init() {
        super.init(contentRect: NSRect(origin: .zero, size: ControlPanelView.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "OSKAR steuert den Mac"
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false // zeichnet die Ansicht selbst; das Fenster müsste ihn sonst bei jedem Bild des Schwarms neu rechnen
        appearance = NSAppearance(named: .darkAqua)
        let host = FirstClickHostingView(rootView: AnyView(ControlPanelRoot()))
        host.sizingOptions = []
        contentView = host
        setContentSize(ControlPanelView.size)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Auf dem Bildschirm, auf dem gerade gearbeitet wird; Dock und Menüleiste bleiben frei.
    func place(_ corner: ControlCorner) {
        guard let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        setFrameOrigin(corner.origin(size: frame.size, in: area))
    }
}
#endif
