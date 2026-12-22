#if os(macOS)
import AppKit
import SwiftUI

/// Was der Mac beim Klingeln zeigt: Uhrzeit, Bezeichnung, „Schlummern“ und „Stopp“ bzw. „Briefing“.
struct MacAlarmPanelView: View {
    static let size = CGSize(width: 400, height: 246)

    @State private var alarms = MacAlarms.shared
    /// Kurz gesperrt: Das Fenster kann unter einem Klick erscheinen, der etwas anderem galt.
    @State private var armed = false
    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        let ringing = alarms.ringing
        let first = ringing.first
        VStack(spacing: 6) {
            Label(heading(first), systemImage: symbol(first))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(glow)
            Text(time(first))
                .font(.system(size: 60, weight: .light, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
            Text(title(first))
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(others(ringing))
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1, reservesSpace: true)
            Spacer(minLength: 0)
            // Bewusst ohne Standardtaste: Return und Leertaste stoppen nichts, wenn jemand gerade woanders tippt
            HStack(spacing: 10) {
                Button { alarms.snooze() } label: {
                    Label("Schlummern", systemImage: "zzz").frame(maxWidth: .infinity)
                }
                .buttonStyle(RingButton(fill: .white.opacity(0.14)))
                Button { alarms.stop() } label: {
                    Label(stopTitle(ringing), systemImage: stopSymbol(ringing)).frame(maxWidth: .infinity)
                }
                .buttonStyle(RingButton(fill: Color(red: 0.2, green: 0.46, blue: 0.85)))
            }
            .disabled(!armed)
        }
        .padding(EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20))
        .frame(width: Self.size.width, height: Self.size.height)
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            armed = true
        }
    }

    private func heading(_ s: RingSession?) -> String {
        switch s?.kind {
        case .timer: "Timer abgelaufen"
        case .followUp: "Nachwecker"
        default: "Wecker"
        }
    }

    private func symbol(_ s: RingSession?) -> String {
        switch s?.kind {
        case .timer: "timer"
        case .followUp: "figure.stand"
        default: "alarm"
        }
    }

    private func time(_ s: RingSession?) -> String {
        // Der Nachwecker zeigt, wie spät es jetzt ist; Wecker und Timer ihre eigene Zeit
        let d = s?.kind == .followUp ? s?.ringingSince : s?.due
        return (d ?? Date()).formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "de_DE")))
    }

    private func title(_ s: RingSession?) -> String {
        guard let s else { return "" }
        if s.kind == .followUp { return "Noch im Bett? Zeit aufzustehen!" }
        return !s.label.isEmpty ? s.label : s.briefing ? "Guten Morgen" : "Zeit aufzustehen"
    }

    private func others(_ all: [RingSession]) -> String {
        let rest = all.dropFirst().map { s in "\(time(s)) \(s.label)".trimmingCharacters(in: .whitespaces) }
        if !rest.isEmpty { return "Dazu: " + rest.joined(separator: ", ") }
        // Nach dem Schlummern oder verspätet steht oben die Weckzeit – dann auch sagen, wie spät es ist
        guard let s = all.first, s.kind != .followUp, let now = s.ringingSince, now.timeIntervalSince(s.due) >= 60 else { return "" }
        return "Jetzt ist es \(now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "de_DE")))) Uhr"
    }

    private func stopTitle(_ all: [RingSession]) -> String {
        if all.contains(where: \.briefing) { return "Briefing" }
        return !all.isEmpty && all.allSatisfy { $0.kind == .followUp } ? "Ich bin wach" : "Stopp"
    }

    private func stopSymbol(_ all: [RingSession]) -> String {
        if all.contains(where: \.briefing) { return "sun.horizon.fill" }
        return !all.isEmpty && all.allSatisfy { $0.kind == .followUp } ? "figure.walk" : "stop.fill"
    }
}

/// Eigene Knöpfe: Die von macOS werden grau, sobald ein Fenster nicht die Tastatur hat – und das hat dieses fast nie.
private struct RingButton: ButtonStyle {
    let fill: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(height: 40)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .opacity(!enabled ? 0.55 : configuration.isPressed ? 0.75 : 1)
    }
}

/// Schwebt über allem, auch über Apps im Vollbild, und nimmt niemandem die Tastatur weg.
final class MacAlarmPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(origin: .zero, size: MacAlarmPanelView.size),
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "OSKAR Wecker"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isMovableByWindowBackground = true
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
        // Feste Größe: Fenster, die ihrer SwiftUI-Ansicht folgen, können sich beim Layout verhaken
        let host = FirstClickHostingView(rootView: AnyView(MacAlarmPanelView().ignoresSafeArea()))
        host.sizingOptions = []
        contentView = host
        setContentSize(MacAlarmPanelView.size)
    }

    override var canBecomeMain: Bool { false }

    /// Esc soll einen Wecker nicht nebenbei beenden.
    override func cancelOperation(_ sender: Any?) {}

    func present() {
        place()
        orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "OSKAR Wecker klingelt", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Oben in der Mitte des Bildschirms, auf dem gerade gearbeitet wird.
    func place() {
        guard let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        setFrameOrigin(NSPoint(x: screen.midX - frame.width / 2, y: screen.maxY - frame.height - 28))
    }
}
#endif
