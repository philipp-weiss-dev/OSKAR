import SwiftUI
import WebKit

/// Fläche, in der ein Werk entsteht und dann bedient wird. Daneben (breit) bzw. darüber (schmal) bleibt Platz für den Schwarm.
struct CreationStageView: View {
    let accent: Color
    @State private var stage = CreationStage.shared
    @State private var space = CGSize.zero

    private var wide: Bool { space.width > 700 }

    var body: some View {
        let layout = stage.size == .gross ? AnyLayout(VStackLayout(spacing: 8)) : wide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 6))
        layout {
            // Die Fläche bleibt beim Wechsel der Größe dieselbe, nur der Platz des Schwarms wandert
            if stage.size != .gross { orb(.normal).frame(width: wide ? min(300, space.width * 0.3) : nil, height: wide ? nil : min(120, space.height * 0.22)) }
            panel
            if stage.size == .gross { orb(.gross).frame(height: 64) }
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
                if let web = stage.web { CreationWebSlot(web: web).id(ObjectIdentifier(web)).transition(.opacity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(stage.clarity)
            .allowsHitTesting(stage.phase == .shown)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage.contentFrame = $0 }
            if let p = stage.problem, stage.phase == .shown { problemBar(p) }
        }
        .frame(maxWidth: stage.size == .klein ? 440 : 1000, maxHeight: stage.size == .klein ? 480 : .infinity)
        .background {
            // Erst nur Licht aus Punkten, die Fläche selbst kommt mit dem Inhalt
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color(red: 0.035, green: 0.05, blue: 0.085).opacity(0.86 * min(1, stage.clarity * 1.2)))
                .overlay { RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(accent.opacity(stage.phase == .shown ? 0.28 : 0.06)) }
                .shadow(color: accent.opacity(stage.phase == .shown ? 0.16 : 0), radius: 34)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage.panelFrame = $0 }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stage.current?.title ?? "Neues Werk")
    }

    private var header: some View {
        HStack(spacing: 4) {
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
            .padding(.leading, 18)
            Spacer(minLength: 8)
            if stage.phase == .shown, let c = stage.current {
                if c.canUndo { button("arrow.uturn.backward", "Letzte Änderung zurücknehmen") { Task { _ = await stage.undo() } } }
                if c.canRedo { button("arrow.uturn.forward", "Änderung wiederherstellen") { Task { _ = await stage.redo() } } }
                if stage.size != .klein { button("minus.magnifyingglass", "Kleiner") { stage.resize(stage.size.smaller) } }
                if stage.size != .gross { button("plus.magnifyingglass", "Größer") { stage.resize(stage.size.bigger) } }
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
        .background(.white.opacity(0.05))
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
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ v: WKWebView, context: Context) {}
}
#else
private struct CreationWebSlot: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ v: WKWebView, context: Context) {}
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
