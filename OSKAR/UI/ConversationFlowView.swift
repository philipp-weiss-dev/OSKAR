import SwiftUI

/// Einstellungen für den Gesprächsfluss: Wie schnell, flüssig und menschlich OSKAR im Gespräch reagiert.
struct ConversationFlowView: View {
    @State private var streamSpeech = Prefs.streamSpeech
    @State private var fastVoice = Prefs.fastVoice
    @State private var fastModel = Prefs.fastModel
    @State private var fillers = Prefs.fillers
    @State private var listenLanguages = Prefs.listenLanguages
    @State private var backchannels = Prefs.backchannels
    @State private var mirrorTempo = Prefs.mirrorTempo
    @State private var echoCancel = Prefs.echoCancel
    @State private var lipTurnCue = Prefs.lipTurnCue
    @State private var speculate = Prefs.speculate
    @State private var timing = TurnTiming.summary
    @State private var smartTurn = SmartTurn.shared.status

    var body: some View {
        Form {
            Section {
                Toggle("Schon beim Schreiben vorlesen", isOn: $streamSpeech)
                    .onChange(of: streamSpeech) { _, v in Prefs.streamSpeech = v }
                Text("OSKAR beginnt nach dem ersten Satz zu sprechen, während der Rest der Antwort noch entsteht.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Kurze Sprachfragen mit schnellem Modell", isOn: $fastVoice)
                    .onChange(of: fastVoice) { _, v in Prefs.fastVoice = v }
                if fastVoice {
                    TextField("Schnelles Modell", text: $fastModel)
                        .autocorrectionDisabled()
                        .onChange(of: fastModel) { _, v in Prefs.fastModel = v.trimmingCharacters(in: .whitespaces) }
                    Text("Nur mit Claude. Für Mac-Bedienung und lange Aufträge bleibt das große Modell.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Vorausdenken", isOn: $speculate)
                    .onChange(of: speculate) { _, v in Prefs.speculate = v }
                Text("Während du noch sprichst, holt OSKAR schon, was er vermutlich braucht (z. B. das Wetter). Es wird nur gelesen, nie etwas verändert.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Schneller antworten") }

            Section {
                ForEach([("de-DE", "Deutsch"), ("en-US", "Englisch"), ("fr-FR", "Französisch"), ("es-ES", "Spanisch"), ("it-IT", "Italienisch"), ("nl-NL", "Niederländisch")], id: \.0) { code, label in
                    Toggle(label, isOn: Binding(
                        get: { listenLanguages.contains(code) },
                        set: { on in
                            listenLanguages = on ? listenLanguages + [code] : listenLanguages.filter { $0 != code }
                            Prefs.listenLanguages = listenLanguages
                        }))
                }
            } header: { Text("Sprachen beim Zuhören") } footer: {
                Text("OSKAR hört in allen gewählten Sprachen gleichzeitig zu, erkennt selbst, welche du sprichst, und antwortet darin – auch mit Personas. Höchstens vier; jede weitere kostet etwas Rechenzeit. Beim ersten Mal lädt das System das Sprachmodell der Sprache (einmalig, von Apple).")
            }

            Section {
                Toggle("Leises „mhm“, wenn du länger erzählst", isOn: $backchannels)
                    .onChange(of: backchannels) { _, v in Prefs.backchannels = v }
                Toggle("Sprechtempo an deines angleichen", isOn: $mirrorTempo)
                    .onChange(of: mirrorTempo) { _, v in Prefs.mirrorTempo = v }
                Text("Im Gesprächsmodus spricht OSKAR etwas schneller, wenn du schnell sprichst, und ruhiger, wenn du ruhig sprichst (höchstens ± 7 %).")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Natürlicher klingen") }

            Section {
                #if os(macOS)
                Toggle("Echounterdrückung", isOn: $echoCancel)
                    .onChange(of: echoCancel) { _, v in Prefs.echoCancel = v }
                Text("OSKAR rechnet seine eigene Stimme aus dem Mikrofon heraus. So kannst du ihn auch über Lautsprecher unterbrechen. Mit Bluetooth-Mikrofon nicht verfügbar.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Kamera als Gesprächssignal", isOn: $lipTurnCue)
                    .onChange(of: lipTurnCue) { _, v in Prefs.lipTurnCue = v }
                Text("Bewegt sich dein Mund noch, wartet OSKAR, auch wenn es kurz still ist. Nur im Gesprächsmodus, Bilder werden nicht gespeichert.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
                LabeledContent("Satzende an der Stimme", value: smartTurn)
                Text("Optional: Mit Tools/smartturn/convert.sh erkennt OSKAR auch an deiner Satzmelodie, ob du fertig bist (Smart Turn, lokal).")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Wer ist dran?") }

            Section {
                Text(timing).font(.callout.monospacedDigit())
                Button("Aktualisieren") { timing = TurnTiming.summary; smartTurn = SmartTurn.shared.status }
            } header: { Text("Gemessener Takt") } footer: {
                Text("Zeit vom Ende deiner Frage bis zum ersten Laut von OSKAR. Im Gespräch zwischen Menschen sind es etwa 0,2 bis 0,5 Sekunden.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Gesprächsfluss")
        .onAppear { SmartTurn.shared.load() }
    }
}
