import SwiftUI
import WebKit

/// Raum, in dem ein Werk entsteht und dann bedient wird. Er hat keinen Rahmen: Der Schwarm sitzt im Werk selbst.
/// Hat ein (älteres) Werk keinen Platz für ihn, bleibt daneben (breit) bzw. darüber (schmal) einer frei.
struct CreationStageView: View {
    let accent: Color
    @State private var stage = CreationStage.shared
    @State private var space = CGSize.zero

    private var wide: Bool { space.width > 700 }

    var body: some View {
        let layout = stage.size == .gross ? AnyLayout(VStackLayout(spacing: 8)) : wide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 6))
        layout {
            // Die Fläche bleibt beim Wechsel der Größe dieselbe, nur der Platz des Schwarms wandert
            if stage.size != .gross, !stage.nested { orb(.normal).frame(width: wide ? min(300, space.width * 0.3) : nil, height: wide ? nil : min(120, space.height * 0.22)) }
            panel
            if stage.size == .gross, !stage.nested { orb(.gross).frame(height: 64) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { space = $0 }
    }

    /// Hier sitzt der Schwarm, solange das Werk zu sehen ist. Antippen geht hindurch zum Schwarm.
    private func orb(_ place: Creation.Size) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if (stage.size == .gross) == (place == .gross) { stage.orbFrame = $0 } }
            .accessibilityHidden(true)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if let web = stage.web { CreationWebSlot(web: web).id(ObjectIdentifier(web)).transition(Self.swap) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Oben und unten löst sich der Inhalt im Dunkeln auf: ein Schleier darüber, keine Maske um die Web-Ansicht
            .overlay {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 12)
                    Spacer(minLength: 0)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 22)
                }
                .allowsHitTesting(false)
            }
            .opacity(stage.clarity)
            .allowsHitTesting(stage.phase == .shown)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage.contentFrame = $0 }
            if let p = stage.problem, stage.phase == .shown { problemBar(p) }
        }
        // Immer die ganze freie Fläche; nur eine einzelne kleine Sache bleibt schmal. Wie breit der Inhalt wird, regelt die Seite (`--page`)
        .frame(maxWidth: stage.size == .klein ? 560 : .infinity, maxHeight: .infinity)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stage.current?.title ?? "Neues Werk")
    }

    /// Die neue Seite ist gleich da, die alte geht erst, wenn jene gezeichnet ist – aber rasch, sonst steht beim Ausprobieren alles doppelt.
    private static let swap = AnyTransition.asymmetric(insertion: .identity, removal: .opacity.animation(.linear(duration: 0.1).delay(0.05)))

    private var header: some View {
        HStack(spacing: 4) {
            // Ist sein Platz im Werk weggescrollt, wartet der Schwarm hier
            Color.clear.frame(width: stage.perched ? 46 : 0, height: 46)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage.perchFrame = $0 }
                .accessibilityHidden(true)
            Group {
                if stage.isBuilding, !stage.note.isEmpty {
                    Text(stage.note).foregroundStyle(accent).contentTransition(.opacity)
                } else {
                    Label(stage.current?.title ?? "", systemImage: CreationSymbol.name(stage.current?.symbol)).foregroundStyle(.white.opacity(0.8))
                }
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .animation(.easeInOut(duration: 0.3), value: stage.note)
            .padding(.leading, stage.perched ? 4 : 20)
            Spacer(minLength: 8)
            if stage.phase == .shown, let c = stage.current {
                if c.canUndo { button("arrow.uturn.backward", "Letzte Änderung zurücknehmen") { Task { _ = await stage.undo() } } }
                if c.canRedo { button("arrow.uturn.forward", "Änderung wiederherstellen") { Task { _ = await stage.redo() } } }
                button("xmark", "Schließen") { stage.close() }
            } else if stage.isBuilding, !stage.note.isEmpty {
                button("xmark", "Abbrechen") { stage.close() }
            }
        }
        .frame(height: 46)
        .padding(.trailing, 8)
    }

    private func problemBar(_ p: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text("Hier klappt etwas noch nicht.").help(p)
            Spacer()
            Button("Reparieren") {
                guard let c = stage.current else { return }
                Task { _ = await stage.build("Behebe diesen Fehler, ohne sonst etwas zu ändern: \(p)", change: c) }
            }
            .buttonStyle(.plain).foregroundStyle(accent).fontWeight(.semibold)
        }
        .font(.footnote)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(.white.opacity(0.07), in: Capsule())
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.65))
                .frame(width: 34, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Das Modell nennt manchmal Zeichen, die es nicht gibt.
enum CreationSymbol {
    static func name(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "sparkles" }
        #if os(macOS)
        return NSImage(systemSymbolName: s, accessibilityDescription: nil) == nil ? "sparkles" : s
        #else
        return UIImage(systemName: s) == nil ? "sparkles" : s
        #endif
    }
}

#if os(macOS)
private struct CreationWebSlot: NSViewRepresentable {
    let web: WKWebView
    /// Hält das Werk bei jeder Größenänderung genau so groß wie seinen Platz.
    final class Slot: NSView {
        override func layout() { super.layout(); fit() }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); fit() }
        override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); fit() }
        func fit() { for v in subviews where v.frame != bounds && bounds.width > 1 && bounds.height > 1 { v.frame = bounds } }
    }
    func makeNSView(context: Context) -> Slot { let s = Slot(); s.addSubview(web); return s }
    func updateNSView(_ v: Slot, context: Context) { v.fit() }
}
#else
private struct CreationWebSlot: UIViewRepresentable {
    let web: WKWebView
    final class Slot: UIView {
        override func layoutSubviews() { super.layoutSubviews(); fit() }
        func fit() { for v in subviews where v.frame != bounds && bounds.width > 1 && bounds.height > 1 { v.frame = bounds } }
    }
    func makeUIView(context: Context) -> Slot { let s = Slot(); s.addSubview(web); return s }
    func updateUIView(_ v: Slot, context: Context) { v.fit() }
}
#endif

/// Alle Werke zum Wiederfinden.
struct CreationListView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = CreationStore.shared
    @State private var doomed: Creation?

    var body: some View {
        NavigationStack {
            Form {
                if store.all.isEmpty {
                    Section {
                        Text("Noch nichts gebaut. Sag oder schreib OSKAR einfach, was du brauchst, zum Beispiel:").foregroundStyle(.secondary)
                        ForEach(["Bau mir eine App, um die Urlaubskosten aufzuteilen", "Mach mir einen Lernplaner für drei Prüfungen", "Erstell eine Simulation, wie Zinsen wachsen"], id: \.self) { Text("„\($0)“") }
                    }
                } else {
                    Section {
                        ForEach(store.all) { c in
                            HStack {
                                Button { dismiss(); Task { _ = await CreationStage.shared.open(c) } } label: {
                                    Label {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(c.title).foregroundStyle(.primary)
                                            Text(c.opened, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    } icon: { Image(systemName: CreationSymbol.name(c.symbol)) }
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button("Löschen", systemImage: "trash", role: .destructive) { doomed = c }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                    } footer: {
                        Text("Werke laufen abgeschottet: ohne Internet und ohne Zugriff auf deine Dateien. Was du darin eingibst, bleibt auf diesem Gerät. Nur wenn du ein Werk ändern lässt, sieht das Modell den Anfang der Daten darin.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Werke")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .confirmationDialog("„\(doomed?.title ?? "")“ löschen?", isPresented: .init(get: { doomed != nil }, set: { if !$0 { doomed = nil } })) {
                Button("Löschen", role: .destructive) { if let d = doomed { CreationStage.shared.delete(d) }; doomed = nil }
            } message: { Text("Das Werk und alles, was du darin eingegeben hast, ist dann weg.") }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }
}
