import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Vorschau einer heiklen Aktion mit „ja / nein / anders …“ – auf dem Mac im schwebenden Fenster,
/// auf iPhone und iPad als Überlagerung.
struct ActionPreviewView: View {
    let preview: ActionPreview
    let offerBrowser: Bool
    @State private var gate = ConfirmGate.shared
    @State private var changing = false
    @State private var wish = ""
    @State private var armed = false
    @FocusState private var wishFocused: Bool

    static let width: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(preview.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if preview.explainable {
                    Spacer(minLength: 0)
                    Button { gate.clickExplain(preview.id) } label: {
                        Image(systemName: gate.explainer == nil ? "questionmark.circle" : "questionmark.circle.fill")
                            .font(.system(size: 20)).foregroundStyle(tint)
                            .frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(gate.explainer == nil ? "Schritt für Schritt erklären, was das Skript tut" : "Erklärung schließen")
                    .accessibilityLabel(gate.explainer == nil ? "Skript erklären" : "Erklärung schließen")
                }
            }
            if !preview.rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(preview.rows.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(row.label).foregroundStyle(.white.opacity(0.55)).frame(width: 64, alignment: .leading)
                            Text(row.value).fontWeight(.medium).foregroundStyle(.white).lineLimit(3)
                                .textSelection(.enabled)
                        }
                        .font(.system(size: 14))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !preview.body.isEmpty { content }
            if let explainer = gate.explainer { ScriptExplanationView(explainer: explainer) }
            if let note = preview.note {
                Text(note).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if offerBrowser {
                Button("Selbst im Browser ansehen") { gate.clickBrowser(preview.id) }.buttonStyle(.bordered)
            }
            answers.frame(height: 34)
            Text(footnote)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(2, reservesSpace: true)
        }
        .padding(20)
        .task(id: preview.id) {
            try? await Task.sleep(for: .seconds(ConfirmGate.armDelay))
            armed = true
        }
    }

    /// Voller Text: kurz, wenn er passt – sonst scrollbar, nie gekürzt.
    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            CappedHeight(limit: 230) {
                ScrollView { bodyText }.scrollBounceBehavior(.basedOnSize)
            }
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            if let hint = preview.lengthHint {
                Text(hint).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private var bodyText: some View {
        Text(preview.body)
            .font(.system(size: 14, design: preview.kind == .script ? .monospaced : .default))
            .foregroundStyle(.white.opacity(0.92))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
    }

    /// Knöpfe – oder das Feld für „anders …“ an derselben Stelle (feste Höhe, das Fenster ändert seine Größe nicht).
    @ViewBuilder private var answers: some View {
        if changing {
            HStack(spacing: 8) {
                TextField("Was soll anders sein?", text: $wish)
                    .textFieldStyle(.roundedBorder)
                    .focused($wishFocused)
                    .onSubmit(sendWish)
                Button("Zurück") { changing = false }
                Button("Ändern", action: sendWish)
                    .disabled(wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .buttonStyle(.bordered)
            .onAppear { wishFocused = true }
        } else {
            // Ablehnen steht zuerst; keine Taste ist Standardtaste – Return erlaubt nie etwas
            HStack(spacing: 8) {
                Button(preview.denyLabel) { gate.clickDeny(preview.id) }
                if preview.offersChange { Button("Anders …") { changing = true } }
                Spacer(minLength: 0)
                if !preview.always.isEmpty {
                    // Menü statt Knopf: Wie weit die Erlaubnis reicht, steht vor dem Klick da
                    Menu("Immer …") {
                        Section("Immer erlauben") {
                            ForEach(preview.always) { rule in
                                Button(rule.offer) { gate.clickAlways(preview.id, rule) }
                            }
                        }
                    }
                    .fixedSize()
                    .accessibilityLabel("Immer erlauben")
                    .disabled(!armed)
                    .help("Künftig ohne Rückfrage ausführen. Ändern unter Einstellungen → Computersteuerung → Immer erlaubt.")
                }
                Button(preview.allowLabel) { gate.clickAllow(preview.id) }
                    .tint(tint)
                    .disabled(!armed)
            }
            .buttonStyle(.bordered)
            .lineLimit(1)
            .minimumScaleFactor(0.8) // schmale iPhones
        }
    }

    private func sendWish() {
        guard !wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        gate.clickChange(preview.id, wish)
    }

    private var footnote: String {
        let end = "Ohne Antwort wird nach \(gate.patience >= 120 ? "\(Int(gate.patience / 60)) Minuten" : "\(Int(gate.patience)) Sekunden") abgelehnt."
        if let note = gate.voiceNote { return note + " " + end }
        guard gate.hearing else { return end }
        let no = preview.offersChange ? "„nein“ oder „anders …“" : "„nein“"
        return (preview.voiceMayAllow ? "Ich höre: „ja, schick ab“, \(no). "
                                      : "Ich höre: \(no). Erlauben geht hier nur per Klick. ") + end
    }

    private var symbol: String {
        switch preview.kind {
        case .message: "envelope"
        case .delete: "trash"
        case .calendar: "calendar"
        case .credentials: "key"
        case .payment: "creditcard"
        case .script: "terminal"
        case .other: "questionmark.circle"
        }
    }

    private var tint: Color {
        switch preview.kind {
        case .delete, .payment, .credentials: Color(red: 1, green: 0.62, blue: 0.45)
        default: Color(red: 0.35, green: 0.65, blue: 1)
        }
    }
}

/// So hoch wie der Inhalt, aber höchstens `limit` (`frame(maxHeight:)` würde immer die volle Höhe nehmen).
private struct CappedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}

/// iPhone/iPad: liegt über der Hauptansicht, solange eine Frage offen ist. Antippen daneben tut nichts.
struct ActionPreviewOverlay: View {
    @State private var gate = ConfirmGate.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let preview = gate.current {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityHidden(true)
                ActionPreviewView(preview: preview, offerBrowser: gate.offerBrowser)
                    .id(preview.id)
                    .frame(maxWidth: ActionPreviewView.width)
                    .background(Color(red: 0.07, green: 0.08, blue: 0.11), in: RoundedRectangle(cornerRadius: 20))
                    .padding(16)
                    .environment(\.colorScheme, .dark)
                    .accessibilityAddTraits(.isModal)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.easeOut(duration: 0.22), value: gate.current?.id)
    }
}

#if os(macOS)
/// Schwebendes Fenster der Rückfrage. Aktiviert OSKAR nicht (die bediente App bleibt vorne), nimmt aber die
/// Tastatur an – so tippt man weder versehentlich in die Ziel-App noch löst Return etwas aus.
final class ActionPreviewPanel: NSPanel, NSWindowDelegate {
    private var onClose: (() -> Void)?

    init(preview: ActionPreview, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(contentRect: NSRect(x: 0, y: 0, width: ActionPreviewView.width, height: 260),
                   styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "OSKAR fragt nach"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .modalPanel
        // Auch über Apps im Vollbild (eigener Space) sichtbar – sonst erscheint die Frage unbemerkt in OSKARs Space.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
        delegate = self

        let root = ActionPreviewView(preview: preview, offerBrowser: ConfirmGate.shared.offerBrowser)
            .frame(width: ActionPreviewView.width)
            .padding(.top, 16) // Platz für den Schließen-Knopf
            .ignoresSafeArea()
        // Größe einmal messen und dann festhalten: Fenster, die ihrer SwiftUI-Ansicht laufend folgen,
        // können sich beim Layout verhaken (Ausnahme auf dem Hauptthread).
        let fit = NSHostingController(rootView: root).sizeThatFits(in: NSSize(width: ActionPreviewView.width, height: 700))
        let host = FirstClickHostingView(rootView: AnyView(root))
        host.sizingOptions = []
        contentView = host
        setContentSize(NSSize(width: ActionPreviewView.width, height: min(max(fit.height, 180), 700)))
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func present() {
        if let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            setFrameOrigin(NSPoint(x: screen.midX - frame.width / 2, y: screen.minY + (screen.height - frame.height) * 0.62))
        }
        orderFrontRegardless()
        makeKey()
    }

    private var plainHeight: CGFloat?

    /// Platz für die Erklärung schaffen bzw. wieder hergeben. Oberkante bleibt stehen, solange der Bildschirm reicht.
    func grow(_ on: Bool) {
        let base = plainHeight ?? frame.height
        plainHeight = base
        var f = frame
        let top = f.maxY
        f.size.height = on ? base + ScriptExplanationView.height + 14 : base
        f.origin.y = top - f.height
        if let area = screen?.visibleFrame {
            f.size.height = min(f.height, area.height)
            f.origin.y = max(area.minY, min(top - f.height, area.maxY - f.height))
        }
        setFrame(f, display: true)
    }

    /// Von der Rückfrage aus schließen (Antwort steht schon fest).
    func dismiss() {
        onClose = nil
        orderOut(nil)
    }

    /// Esc und der Schließen-Knopf lehnen ab.
    override func cancelOperation(_ sender: Any?) { onClose?() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onClose?()
        return false // `dismiss` räumt das Fenster weg
    }
}

/// Der erste Klick zählt, auch wenn das Fenster gerade nicht die Tastatur hat.
final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
#endif
