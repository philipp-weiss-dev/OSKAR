#if os(macOS)
import AppKit
import SwiftUI

/// Live-Bild vom iPhone, während OSKAR es bedient. Der Schwarm fliegt darüber und zeigt, wohin getippt wird.
@MainActor
final class PhoneMirrorWindow {
    static let shared = PhoneMirrorWindow()
    static let height: CGFloat = 620, bar: CGFloat = 34

    private var panel: NSPanel?
    private init() {}

    /// Bildfläche ohne Leiste (AppKit-Koordinaten).
    var imageFrame: CGRect {
        guard let f = panel?.frame else { return NSScreen.main?.visibleFrame ?? .zero }
        return CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height - Self.bar)
    }

    func show(ratio: CGFloat) {
        guard panel == nil, let area = NSScreen.main?.visibleFrame else { return }
        let h = min(Self.height, area.height - Self.bar - 40), w = h * ratio
        let p = NSPanel(contentRect: CGRect(x: area.minX + 24, y: area.midY - (h + Self.bar) / 2, width: w, height: h + Self.bar),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        // Unter dem Schwarm und den Rückfragen
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.contentView = NSHostingView(rootView: PhoneMirrorView())
        p.orderFrontRegardless()
        panel = p
    }

    func hide() { panel?.orderOut(nil); panel = nil }
}

private struct PhoneMirrorView: View {
    @State private var hand = PhoneHand.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "iphone")
                Text(hand.note.isEmpty ? "OSKAR am iPhone" : "OSKAR \(hand.note)").lineLimit(1)
                Spacer()
                Button("Stopp") { hand.stopByUser() }.controlSize(.small)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .frame(height: PhoneMirrorWindow.bar)
            ZStack {
                Color.black
                if let p = hand.picture { Image(nsImage: p).resizable().accessibilityLabel("Bild vom iPhone") } else { ProgressView().controlSize(.small) }
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
#endif
