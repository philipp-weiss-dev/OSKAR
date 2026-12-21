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
    @State private var mirrorVoice = Prefs.mirrorVoice
    @State private var breaths = Prefs.breaths
    @State private var laughter = Prefs.laughter
    @State private var roomSound = Prefs.roomSound
    @State private var roomAmount = Prefs.roomAmount
    @State private var previewing = false
    @State private var openThreads = Prefs.openThreads
    @State private var selfFacts = Prefs.selfFacts
    @State private var wordFinder = Prefs.wordFinder
    @State private var noticeHabits = Prefs.noticeHabits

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
                Toggle("Lautstärke und Lebhaftigkeit angleichen", isOn: $mirrorVoice)
                    .onChange(of: mirrorVoice) { _, v in Prefs.mirrorVoice = v }
                Text("Sprichst du leise, antwortet OSKAR leiser; klingst du aufgeregt, wird die eigene Stimme etwas lebhafter.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Atmen (eigene Stimme)", isOn: $breaths)
                    .onChange(of: breaths) { _, v in Prefs.breaths = v }
                Text("Vor längeren Sätzen ein leiser, echter Atemzug – ausgeschnitten aus deiner Stimmprobe, nicht künstlich erzeugt.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Lachen und Schmunzeln", isOn: $laughter)
                    .onChange(of: laughter) { _, v in Prefs.laughter = v }
                Text("Selten, nur wenn etwas wirklich witzig ist. Hörbar mit eigener Stimme, wenn dort Lach-Clips erzeugt wurden (Eigene Stimmen), sonst lacht nur der Schwarm.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Natürlicher klingen") }

            Section {
                Toggle("Raumklang", isOn: $roomSound)
                    .onChange(of: roomSound) { _, v in Prefs.roomSound = v; SpeechOutput.shared.applyRoom() }
                HStack {
                    Text("Stärke")
                    Slider(value: $roomAmount, in: 2...10, step: 1)
                        .onChange(of: roomAmount) { _, v in Prefs.roomAmount = v; SpeechOutput.shared.applyRoom() }
                    Text("\(Int(roomAmount)) %").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                Button(previewing ? "Spielt …" : "Probehören (ohne, dann mit)") {
                    previewing = true
                    Task { await SpeechOutput.shared.previewRoom(amount: roomAmount); previewing = false }
                }
                .disabled(previewing)
            } header: { Text("Zum Testen") } footer: {
                Text("Ein Hauch Hall wie in einem kleinen Zimmer – die Stimme klingt dann eher „bei dir im Raum“ als direkt im Ohr. Aus, bis du es einschaltest. Probehören spielt denselben Satz erst trocken, dann mit Raum.")
            }

            Section {
                Toggle("Später nachfragen", isOn: $openThreads)
                    .onChange(of: openThreads) { _, v in Prefs.openThreads = v }
                Text("Erzählst du von etwas, das noch aussteht (Arzttermin, Prüfung, Gespräch), fragt OSKAR danach, wie es war – höchstens einmal am Tag.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Eigene Vorlieben", isOn: $selfFacts)
                    .onChange(of: selfFacts) { _, v in Prefs.selfFacts = v; Prefs.personaVersion += 1 }
                Text("OSKAR merkt sich, was er selbst mag oder findet, und bleibt dabei. Ansehen und löschen unter „Was OSKAR über sich weiß“.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Wort auf der Zunge", isOn: $wordFinder)
                    .onChange(of: wordFinder) { _, v in Prefs.wordFinder = v }
                Text("Suchst du nach einem Wort („wie heißt das nochmal …“), bietet OSKAR es leise an, ohne dir ins Wort zu fallen.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Bemerken, wenn etwas anders ist", isOn: $noticeHabits)
                    .onChange(of: noticeHabits) { _, v in Prefs.noticeHabits = v }
                Text("Zum Beispiel, wenn du viel früher als sonst da bist. Selten, höchstens einmal am Tag.")
                    .font(.footnote).foregroundStyle(.secondary)
                NavigationLink("Was OSKAR über sich weiß") { SelfFactsView() }
            } header: { Text("Wie ein Gegenüber") }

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

/// Was OSKAR (bzw. die aktive Persona) sich über sich selbst gemerkt hat – ansehen und löschen; dazu offene Fäden.
struct SelfFactsView: View {
    @State private var facts = Humanity.selfFacts
    @State private var threads = Humanity.threads

    var body: some View {
        Form {
            Section {
                if facts.isEmpty { Text("Noch nichts – entsteht, wenn du nach seiner Meinung fragst.").foregroundStyle(.secondary) }
                ForEach(facts) { f in
                    HStack {
                        Text(f.text)
                        Spacer()
                        Button(role: .destructive) {
                            Humanity.selfFacts.removeAll { $0.id == f.id }
                            facts = Humanity.selfFacts
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
            } header: { Text("Eigene Vorlieben (\(Personas.active.name))") }

            Section {
                let open = threads.filter { !$0.asked }
                if open.isEmpty { Text("Nichts offen.").foregroundStyle(.secondary) }
                ForEach(open) { t in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(t.text)
                            Text("nachfragen ab \(t.due.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Humanity.threads.removeAll { $0.id == t.id }
                            threads = Humanity.threads
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
            } header: { Text("Offene Fäden") }
        }
        .formStyle(.grouped)
        .navigationTitle("Was OSKAR über sich weiß")
    }
}
