#if os(macOS)
import SwiftUI

/// Abläufe, die der Nutzer OSKAR vorgeführt hat: ansehen, nachmachen lassen, löschen.
struct RoutinesView: View {
    @State private var routines = Routines.all
    @State private var result = ""

    var body: some View {
        Form {
            if routines.isEmpty {
                Text("Noch nichts vorgeführt. Sag z. B. „Ich zeig dir, wie man die Zeiterfassung macht“ und mach es einmal vor – OSKAR schaut zu und kann es danach auf Zuruf nachmachen.")
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(routines) { r in
                        DisclosureGroup {
                            ForEach(Array(r.steps.enumerated()), id: \.offset) { i, s in
                                HStack(alignment: .firstTextBaseline) {
                                    Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                                    Text(s.spoken)
                                    if let p = r.params.first(where: { $0.step == i }) {
                                        Text(p.name).font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(.blue.opacity(0.2), in: Capsule())
                                    }
                                }
                                .font(.callout)
                            }
                            HStack {
                                Button("Nachmachen") {
                                    Task { result = await RoutinePlayer.run(r); routines = Routines.all }
                                }
                                Spacer()
                                Button("Löschen", role: .destructive) { remove(r.id) }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name).bold()
                                if !r.summary.isEmpty { Text(r.summary).font(.caption).foregroundStyle(.secondary) }
                                Text("\(r.steps.count) Schritte · \(r.runs)× nachgemacht")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu { Button("Löschen", role: .destructive) { remove(r.id) } }
                    }
                } footer: {
                    Text("Blau markierte Schritte sind veränderlich – sag den Wert beim Aufruf mit, z. B. „Zeiterfassung für Projekt Beta“. Passwörter werden nie aufgezeichnet; riskante Schritte (Senden, Löschen …) fragt OSKAR vorher ab.")
                }
                if !result.isEmpty { Section { Text(result).font(.callout) } }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Vorgeführte Abläufe")
        .onAppear { routines = Routines.all }
    }

    private func remove(_ id: UUID) {
        Routines.delete(id)
        routines = Routines.all
    }
}
#endif
