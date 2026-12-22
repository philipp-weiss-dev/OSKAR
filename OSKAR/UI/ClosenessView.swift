import SwiftUI

/// Einstellungen für die Nähe zu OSKAR: gemeinsame Geschichte (ansehen, löschen), stille Gesellschaft, ehrliche Unsicherheit.
struct ClosenessView: View {
    private struct Group: Identifiable {
        let id: String
        let name: String
        var moments: [SharedHistory.Moment]
    }

    @State private var remembers = Prefs.sharedMoments
    @State private var certainty = Prefs.showCertainty
    @State private var closing = Prefs.companyClosing
    @State private var groups: [Group] = []
    /// Persona, deren Momente gleich alle gelöscht werden sollen (nach Rückfrage).
    @State private var clearing: Group?
    /// Gewählte Dauer in Minuten, 0 = offen.
    @State private var minutes = 60
    private let company = QuietCompany.shared

    var body: some View {
        Form {
            Section {
                Toggle("Gemeinsame Momente merken", isOn: $remembers)
                    .onChange(of: remembers) { _, v in Prefs.sharedMoments = v; Prefs.personaVersion += 1 }
            } header: { Text("Gemeinsame Geschichte") } footer: {
                Text("Insider-Witze, begonnene Projekte, Erfolge, besondere Tage. OSKAR merkt sie sich still und knüpft selten daran an, etwa an einem Jahrestag. Gesundheit, Geld, Streit und Geheimnisse anderer hält er nicht fest. Die Liste liegt auf diesem Gerät und ist in einem Profil-Export enthalten; erwähnt OSKAR einen Moment, geht dieser eine Satz an das Modell, das gerade antwortet.")
            }

            if groups.isEmpty {
                Section { Text("Noch keine gemeinsamen Momente.").foregroundStyle(.secondary) }
            }
            ForEach(groups) { g in
                Section {
                    ForEach(g.moments) { m in row(m, in: g) }
                    Button("Alle löschen", role: .destructive) { clearing = g }
                } header: { Text("Mit \(g.name)") }
            }

            Section {
                if let s = company.session {
                    LabeledContent("Gerade still dabei", value: Self.ending(s))
                    Button("Beenden") { company.end() }
                } else {
                    Picker("Dauer", selection: $minutes) {
                        Text("Offen").tag(0)
                        Text("25 Minuten").tag(25)
                        Text("50 Minuten").tag(50)
                        Text("1 Stunde").tag(60)
                        Text("2 Stunden").tag(120)
                    }
                    Button("Leiste mir Gesellschaft") { company.start(minutes: minutes == 0 ? nil : minutes) }
                }
                Toggle("Am Ende kurz verabschieden", isOn: $closing)
                    .onChange(of: closing) { _, v in Prefs.companyClosing = v }
            } header: { Text("Stille Gesellschaft") } footer: {
                Text("OSKAR ist einfach da: Der Schwarm wird ruhiger, von sich aus meldet er sich nur bei Weckern, fälligen Erinnerungen und Rückfragen. Auch per Stimme: „Leiste mir eine Stunde Gesellschaft“, zum Beenden „Ich bin fertig“.")
            }

            Section {
                Toggle("Unsicherheit zeigen", isOn: $certainty)
                    .onChange(of: certainty) { _, v in Prefs.showCertainty = v; Prefs.personaVersion += 1 }
            } header: { Text("Ehrlichkeit") } footer: {
                Text("Ist OSKAR sich bei etwas wirklich nicht sicher, sagt er es – und Stimme und Schwarm zögern dabei ein wenig.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Nähe")
        .task { reload() }
        .confirmationDialog("Alle gemeinsamen Momente löschen?", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
                            titleVisibility: .visible, presenting: clearing) { g in
            Button("Alle löschen", role: .destructive) { SharedHistory.removeAll(of: g.id); reload() }
            Button("Abbrechen", role: .cancel) {}
        } message: { g in
            Text("\(g.moments.count == 1 ? "Ein Eintrag" : "\(g.moments.count) Einträge") mit \(g.name). Das lässt sich nicht rückgängig machen.")
        }
    }

    private func row(_ m: SharedHistory.Moment, in g: Group) -> some View {
        HStack(spacing: 12) {
            Image(systemName: m.kind.symbol).foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.text)
                Text("\(m.kind.label) · \(m.at.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) { SharedHistory.remove(m.id, of: g.id); reload() } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Löschen: \(m.text)")
        }
    }

    private func reload() {
        groups = SharedHistory.personasWithMoments().map { p in
            Group(id: p.id, name: p.name, moments: SharedHistory.moments(of: p.id).sorted { $0.at > $1.at })
        }.filter { !$0.moments.isEmpty }
    }

    static func ending(_ s: QuietCompany.Session) -> String {
        s.until.map { "bis \($0.formatted(date: .omitted, time: .shortened))" } ?? "offen"
    }
}

/// Kleine Anzeige in der Hauptansicht, solange OSKAR still dabei ist – mit Knopf zum Beenden. Ohne laufende Uhr.
struct QuietCompanyBanner: View {
    let accent: Color
    private let company = QuietCompany.shared

    var body: some View {
        if let s = company.session {
            HStack(spacing: 10) {
                Image(systemName: "moon.stars").foregroundStyle(accent)
                Text(s.until == nil ? "Still dabei" : "Still dabei \(ClosenessView.ending(s))")
                    .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                Button { company.end() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).accessibilityLabel("Stille Gesellschaft beenden")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.white.opacity(0.08), in: Capsule())
            .transition(.opacity)
        }
    }
}
