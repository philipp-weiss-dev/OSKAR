#if os(macOS)
import SwiftUI

/// Auswahl des Modells auf dem Gerät samt Laden und Löschen (Einstellungen → Gehirn).
struct LocalBrainRow: View {
    @State private var choice = Prefs.localBrain
    @State private var askDelete = false
    private var store: LocalModelStore { .shared }
    private var size: String { LocalModelStore.totalBytes.formatted(.byteCount(style: .file)) }

    var body: some View {
        Picker("Auf dem Gerät", selection: $choice) {
            Text("Apple Intelligence").tag(LocalBrainChoice.apple)
            Text(store.phase == .ready ? LocalModelStore.title : "\(LocalModelStore.title) (nicht geladen)").tag(LocalBrainChoice.qwen)
        }
        .onChange(of: choice) { _, new in
            guard Prefs.localBrain != new else { return }
            Prefs.localBrain = new
            if new == .apple { LocalModelStore.unload() }
        }

        switch store.phase {
        case .missing where choice == .qwen:
            HStack {
                Text("Einmal laden: \(size). Bis dahin antwortet Apple Intelligence.")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Laden") { store.download() }
            }
        case .loading(let part):
            HStack {
                ProgressView(value: part) { Text("Lade \(LocalModelStore.title) – \(Int(part * 100)) % von \(size)").font(.footnote) }
                Button("Abbrechen") { store.cancel() }
            }
        case .failed(let why):
            HStack {
                Label(why, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                Spacer()
                Button("Erneut laden") { store.download() }
            }
        case .ready:
            HStack {
                Text("\(LocalModelStore.title) belegt \(size) auf der Platte und im Betrieb rund 3 GB Arbeitsspeicher.")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Löschen", role: .destructive) { askDelete = true }
            }
            .confirmationDialog("\(LocalModelStore.title) löschen?", isPresented: $askDelete) {
                Button("Löschen", role: .destructive) { store.delete(); choice = .apple }
            } message: { Text("Zum Benutzen musst du es danach neu laden (\(size)).") }
        default: EmptyView()
        }
    }
}
#endif
