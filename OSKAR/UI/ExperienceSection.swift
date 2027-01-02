import SwiftUI

/// Einstellungen → „Erlebnis“: alles, was OSKAR als Gegenüber ausmacht, an einer Stelle – je Funktion ein Schalter.
/// Eigene View: hält die ohnehin große Einstellungsliste für den Compiler klein.
struct ExperienceSection: View {
    @AppStorage("swarmFigures") private var figures = true
    @AppStorage("swarmBoard") private var board = true
    @AppStorage("voiceApproval") private var voiceApproval = true
    @AppStorage("quietCompanyOn") private var quietCompany = true
    @State private var liveliness = Prefs.liveliness
    // Nur beim Erscheinen gelesen, nicht im body: Die Aufgabenliste ändert sich während der Nachtschicht ständig.
    @State private var nightDetail = ""
    @State private var devicesDetail = ""
    #if os(macOS)
    @State private var threadResume = Prefs.threadResume
    @State private var pointContext = Prefs.pointContext
    #endif

    var body: some View {
        Section {
            links
            Picker("Lebendigkeit", selection: $liveliness) {
                ForEach(Liveliness.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .onChange(of: liveliness) { _, v in Prefs.liveliness = v }
            Text(liveliness.detail).font(.footnote).foregroundStyle(.secondary)
            Toggle("Schwarm formt Zeichen", isOn: $figures)
                .onChange(of: figures) { _, on in if !on { SwarmSignal.shared.endTimer(); SwarmSignal.shared.clearFigure() } }
            Toggle("Tafel im Schwarm beim Erklären", isOn: $board)
                .onChange(of: board) { _, on in if !on { SwarmBoard.shared.close() } }
            Toggle("Stille Gesellschaft", isOn: $quietCompany)
                .onChange(of: quietCompany) { _, on in if !on { QuietCompany.shared.end() } }
            #if os(macOS)
            Toggle("Faden wieder aufnehmen („Wo war ich?“)", isOn: $threadResume)
                .onChange(of: threadResume) { _, on in Prefs.threadResume = on; ThreadResume.shared.restart() }
            Toggle("Zeigen und reden („Mach das kürzer“)", isOn: $pointContext)
                .onChange(of: pointContext) { _, on in Prefs.pointContext = on; PointContext.shared.restart() }
            #endif
            Toggle("Rückfragen per Stimme beantworten", isOn: $voiceApproval)
        } header: { Text("Erlebnis") } footer: { Text(Self.footer) }
        .onAppear(perform: refresh)
    }

    @ViewBuilder private var links: some View {
        NavigationLink { ClosenessView() } label: {
            row("Nähe", detail: "Gemeinsame Geschichte, stille Gesellschaft", symbol: "heart")
        }
        NavigationLink { TasteView() } label: {
            row("Geschmack", detail: "Vorlieben und Musik, die OSKAR kennt", symbol: "music.note.list")
        }
        NavigationLink { NightShiftView() } label: { row("Nachtschicht", detail: nightDetail, symbol: "moon.stars") }
        NavigationLink { DevicesView() } label: { row("Geräte", detail: devicesDetail, symbol: "macbook.and.iphone") }
    }

    private func refresh() {
        let open = NightShift.shared.tasks.filter { $0.state == .queued }.count
        nightDetail = !Prefs.nightShiftAuto ? "Nur auf Zuruf" : open == 0 ? "An – nichts vorgemerkt" : open == 1 ? "1 Aufgabe wartet" : "\(open) Aufgaben warten"
        devicesDetail = Prefs.devicesOn ? "An – OSKAR kommt mit" : "Aus"
    }

    private func row(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color(red: 0.42, green: 0.72, blue: 1))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private static var footer: String {
        var s = "Per Stimme: „Nein“ und „anders …“ gehen bei jeder Rückfrage. „Ja, schick ab“ gilt nur für Nachrichten, deren Empfänger und Text du siehst – alles andere braucht einen Klick."
        #if os(macOS)
        s += "\n\nZeigen und reden: Nur bei solchen Fragen liest OSKAR den markierten Text oder das Element unter der Maus und gibt es an das gewählte Modell. Ersetzen geht nur, wenn er den Mac bedienen darf."
        #endif
        return s
    }
}
