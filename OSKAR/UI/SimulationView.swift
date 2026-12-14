import SwiftUI

/// Übung auswählen: Vorstellungsgespräch, Prüfung, Verhandlung … oder eine eigene Situation beschreiben.
struct SimulationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var custom = ""
    @State private var customEnglish = false
    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(RolePlay.presets) { p in
                        Button {
                            start(p.title, p.scenario, p.language)
                        } label: {
                            Label {
                                Text(p.title).foregroundStyle(.primary)
                            } icon: { Image(systemName: p.symbol).foregroundStyle(glow) }
                        }
                    }
                } header: { Text("Üben") } footer: {
                    Text("OSKAR spielt die andere Seite, du antwortest per Sprache – freihändig. „Tipp“ gibt einen Hinweis, „Feedback“ beendet die Übung mit einer Auswertung, „Abbrechen“ beendet ohne. In der Simulation wird nichts ausgeführt oder verschickt.")
                }
                Section {
                    TextField("z. B. „Mein Vermieter will die Kaution nicht zurückzahlen“", text: $custom, axis: .vertical)
                        .lineLimit(2...5)
                    Toggle("Auf Englisch", isOn: $customEnglish)
                    Button {
                        start("Simulation", "Vom Nutzer beschriebene Situation, die er üben möchte – spiel die andere Person: " + custom,
                              customEnglish ? "en-US" : Prefs.language)
                    } label: { Label("Eigene Situation starten", systemImage: "play.circle") }
                    .disabled(custom.trimmingCharacters(in: .whitespaces).count < 5)
                } header: { Text("Eigene Situation") }
            }
            .formStyle(.grouped)
            .navigationTitle("Simulation")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private func start(_ title: String, _ scenario: String, _ language: String) {
        dismiss()
        Task {
            if model.simulation != nil { await model.endSimulation(feedback: false) }
            await model.startSimulation(title: title, scenario: scenario, language: language)
        }
    }
}
