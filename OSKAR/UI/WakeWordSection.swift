import SwiftUI

/// Einstellungen → Zuhören mit „Hey Oskar“ starten statt durch Antippen.
struct WakeWordSection: View {
    @State private var on = Prefs.wakeWord
    @State private var wake = WakeWord.shared

    var body: some View {
        Section {
            Toggle(names.count > 1 ? "Mit „Hey“ und Namen aktivieren" : "Mit „Hey Oskar“ aktivieren", isOn: $on)
                .disabled(!WakeWord.supported)
                .onChange(of: on) { _, v in
                    Prefs.wakeWord = v
                    wake.refresh()
                }
            if on, WakeWord.supported {
                switch wake.state {
                case .waiting:
                    Label("Wartet auf " + names.map { "„Hey \($0)“" }.formatted(.list(type: .or).locale(Locale(identifier: "de"))), systemImage: "waveform").font(.footnote).foregroundStyle(.green)
                case .paused:
                    Label("Macht Pause, solange OSKAR beschäftigt ist", systemImage: "pause.circle").font(.footnote).foregroundStyle(.secondary)
                case .problem(let text):
                    Label(text, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                case .off:
                    EmptyView()
                }
            }
        } header: { Text("Zuhören per Sprache") } footer: { Text(footer) }
    }

    private var names: [String] { ["Oskar"] + Personas.custom.map(\.spokenName) }

    private var footer: String {
        guard WakeWord.supported else { return "Braucht macOS 26 bzw. iOS 26." }
        let others = names.count > 1 ? "Mit dem Namen einer anderen Persona, z. B. „Hey \(names[1])“, antwortet gleich sie. " : ""
        let common = "Sag „Hey Oskar“ und gleich deine Frage dazu – ohne Antippen. \(others)Dafür bleibt das Mikrofon offen (oranger Punkt). Erkannt wird nur auf dem Gerät; was nicht an OSKAR gerichtet ist, wird sofort verworfen. "
        #if os(macOS)
        return common + "Funktioniert auch, wenn OSKAR im Hintergrund läuft."
        #else
        return common + "Funktioniert, solange OSKAR geöffnet ist, und braucht etwas mehr Akku."
        #endif
    }
}
