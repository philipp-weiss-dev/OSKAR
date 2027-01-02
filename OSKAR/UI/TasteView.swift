import SwiftUI

/// Das Geschmacksprofil ansehen, korrigieren und neu auswerten (`TasteProfile`).
struct TasteView: View {
    @State private var on = Prefs.tasteProfile
    @State private var entries = TasteProfile.entries
    @State private var listens = TasteProfile.listens
    @State private var message = ""
    @State private var busy = false
    @State private var clearing = false
    /// nil = nicht bei Spotify angemeldet oder noch nicht geprüft
    @State private var spotifyAllowed: Bool?

    var body: some View {
        Form {
            Section {
                Toggle("Geschmack kennenlernen", isOn: $on)
                    .onChange(of: on) { _, v in Prefs.tasteProfile = v }
            } footer: {
                Text("OSKAR achtet darauf, was du über deine Vorlieben sagst und welche Musik du hörst, und berücksichtigt es bei offenen Fragen wie „Was soll ich heute kochen?“ oder „Spiel was Schönes“. Gesundheit, Geld und Beziehungen hält er hier nicht fest. Das Profil liegt auf diesem Gerät und ist in einem Profil-Export enthalten; Auswertung und Antworten laufen über das Modell, das du eingestellt hast.")
            }

            if entries.isEmpty {
                Section { Text("Noch kein Profil. Erzähl OSKAR, was du magst, oder hör Musik über ihn.").foregroundStyle(.secondary) }
            }
            ForEach(TasteProfile.Area.allCases.filter { a in entries.contains { $0.area == a } }) { area in
                Section {
                    ForEach(entries.filter { $0.area == area }) { row($0) }
                } header: { Label(area.label, systemImage: area.symbol) }
            }

            Section {
                Button(busy ? "Wird ausgewertet …" : "Jetzt auswerten") { refresh() }.disabled(busy || !on)
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if spotifyAllowed == false {
                    Button("Spotify-Favoriten freigeben") { allowSpotify() }
                }
            } footer: {
                Text(spotifyAllowed == false
                    ? "Für deine Lieblingskünstler und zuletzt gehörten Songs braucht OSKAR eine zusätzliche Erlaubnis von Spotify. Bis dahin zählt nur, was über OSKAR läuft."
                    : "Sonst wertet OSKAR Gespräche nach einigen Äußerungen aus und Musik einmal pro Woche.")
            }

            if !listens.isEmpty {
                Section {
                    ForEach(listens.sorted { ($0.count, $0.last) > ($1.count, $1.last) }.prefix(10)) { l in
                        LabeledContent { Text("\(l.count)×").monospacedDigit() } label: {
                            Text(l.name)
                            Text(l.artist)
                        }
                    }
                } header: { Text("Über OSKAR gehört") }
            }

            if !entries.isEmpty || !listens.isEmpty || !TasteProfile.notes.isEmpty {
                Section { Button("Alles löschen", role: .destructive) { clearing = true } }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Geschmack")
        .task { reload(); await checkSpotify() }
        .confirmationDialog("Geschmacksprofil löschen?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Alles löschen", role: .destructive) { TasteProfile.removeAll(); message = ""; reload() }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Profil, Hörprotokoll und vorgemerkte Äußerungen. Das lässt sich nicht rückgängig machen.") }
    }

    private func row(_ e: TasteProfile.Entry) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.text)
                Text("\(e.source == .said ? "Aus Gesprächen" : "Aus gehörter Musik") · \(e.at.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) { TasteProfile.remove(e.id); reload() } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Stimmt nicht, löschen: \(e.text)")
        }
    }

    private func reload() { entries = TasteProfile.entries; listens = TasteProfile.listens }

    private func checkSpotify() async {
        guard SpotifyAuth.shared.isLoggedIn, (try? await SpotifyAuth.shared.token()) != nil else { spotifyAllowed = nil; return }
        spotifyAllowed = SpotifyAuth.shared.canReadTaste
    }

    private func refresh() {
        busy = true
        Task { message = await TasteProfile.refresh(); busy = false; reload() }
    }

    private func allowSpotify() {
        Task {
            do { try await SpotifyAuth.shared.login(); await checkSpotify(); if spotifyAllowed == true { refresh() } }
            catch { message = error.localizedDescription }
        }
    }
}
