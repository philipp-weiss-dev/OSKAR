import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var apiKey = Keychain.get("anthropicKey")
    @State private var spotifyId = Keychain.get("spotifyClientId")
    @State private var personaSummary = SettingsView.personasSummary
    /// Stimme wurde von einer Unterseite (Personas) geändert → beim Abgleich nicht vorsprechen.
    @State private var syncingVoice = false
    @State private var factCount = Prefs.facts.count
    @State private var briefingSummary = BriefingSettingsView.summary
    // Profil-Übertragung
    @State private var showExportSheet = false
    @State private var exportFile: ProfileFile?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var importData: Data?
    @State private var importPassword = ""
    @State private var askImportPassword = false
    @State private var transferMessage = ""
    @State private var importDone = false
    @State private var language = Prefs.language
    @AppStorage("blurFaces") private var blurFaces = false
    @State private var modelID = Prefs.model
    @State private var computerControl = Prefs.computerControl
    #if os(macOS)
    @AppStorage(SwarmStyle.key) private var swarmStyle = SwarmStyle.full
    @AppStorage(OskarBrowser.watchKey) private var browserWatch = true
    @AppStorage(ControlCorner.key) private var controlCorner = ControlCorner.bottomRight
    #endif
    @AppStorage("speakTypedReplies") private var speakTypedReplies = true
    #if os(macOS)
    @AppStorage("duckMusic") private var duckMusic = true
    @AppStorage("duckLevel") private var duckLevel = 50
    #endif
    @AppStorage("builtInMicWithBluetooth") private var builtInMicWithBluetooth = true
    @AppStorage("chatHeight") private var chatHeight: Double = 460
    @AppStorage("chatFontSize") private var chatFontSize: Double = 15
    @AppStorage("chatFontDesign") private var chatFontDesign = "default"
    @State private var musicVisualizer = Prefs.musicVisualizer
    #if os(macOS)
    @State private var danceToSound = Prefs.danceToSound
    @State private var danceOffset = Double(Prefs.danceOffset)
    @State private var danceStyle = Prefs.danceStyle
    @State private var danceSpecials = Prefs.danceSpecials
    @State private var danceColors = Prefs.danceColors
    #endif
    @State private var voiceID = Prefs.voiceID
    @State private var cloneVoices = CloneVoice.all()
    @State private var speechRate = Prefs.speechRate
    @AppStorage("ringSound1") private var ring1 = AlarmSound.sanft.rawValue
    @AppStorage("ringSound2") private var ring2 = AlarmSound.klassisch.rawValue
    @AppStorage("ringSound3") private var ring3 = AlarmSound.dringend.rawValue
    @AppStorage("safeWakeMinutes") private var safeWakeMinutes = 1
    @AppStorage("safeWake.steps") private var swSteps = true
    @AppStorage("safeWake.unlock") private var swUnlock = true
    @AppStorage("safeWake.charger") private var swCharger = true
    @AppStorage("safeWake.posture") private var swPosture = true
    @State private var engine = Prefs.engine
    @State private var kitURL = Prefs.kitBaseURL
    @State private var kitKey = Keychain.get("kitToolboxKey")
    @State private var kitModel = Prefs.kitModel
    @State private var kitTools = Prefs.kitToolsEnabled
    @State private var kitModels: [String] = []
    @State private var kitMessage = ""
    @State private var spotifyLoggedIn = SpotifyAuth.shared.isLoggedIn
    @State private var spotifyMessage = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        PersonasView()
                    } label: {
                        settingsRow("Personas", detail: personaSummary, symbol: "person.2.crop.square.stack")
                    }
                    NavigationLink {
                        AppActionsView()
                    } label: {
                        settingsRow("Apps für Aktionen", detail: "Navigation: " + AppAction.navigation.choiceLabel, symbol: "square.grid.2x2")
                    }
                    NavigationLink {
                        SilentSpeechView()
                    } label: {
                        settingsRow("Lautlos sprechen", detail: Prefs.silentSpeech ? "An – liest von den Lippen" : "Aus", symbol: "mouth")
                    }
                    #if os(macOS)
                    NavigationLink {
                        PresenceView()
                    } label: {
                        settingsRow("Anwesenheit", detail: Prefs.presenceOn ? (Prefs.presenceVerify ? "An – prüft, wer zurückkommt" : "An") : "Aus", symbol: "figure.walk.arrival")
                    }
                    NavigationLink {
                        HaruSettingsView()
                    } label: {
                        settingsRow("Gesprächsmodus mit Haru", detail: Prefs.haruEnabled ? "An – Full-Duplex, lokal" : "Aus", symbol: "person.wave.2")
                    }
                    NavigationLink {
                        SituationRemindersView()
                    } label: {
                        let n = SituationWatch.shared.reminders.count
                        settingsRow("Erinnerungen an Situationen", detail: n == 0 ? "Keine" : n == 1 ? "1 aktiv" : "\(n) aktiv", symbol: "location.viewfinder")
                    }
                    NavigationLink {
                        RewindView()
                    } label: {
                        settingsRow("Rewind", detail: Prefs.rewindOn ? (Prefs.rewindAudio ? "An – mit Ton-Rückblick" : "An") : "Aus", symbol: "clock.arrow.circlepath")
                    }
                    #endif
                    NavigationLink {
                        AboutYouView()
                    } label: {
                        settingsRow("Über dich", detail: factCount == 0 ? "Noch nichts notiert" : factCount == 1 ? "1 Notiz" : "\(factCount) Notizen", symbol: "person.text.rectangle")
                    }
                    Picker("Sprache", selection: $language) {
                        Text("Deutsch").tag("de-DE")
                        Text("English").tag("en-US")
                    }
                } header: { Text("OSKAR") }

                WakeWordSection()

                Section {
                    NavigationLink {
                        KnownVoicesView()
                    } label: {
                        settingsRow("Bekannte Stimmen", detail: KnownVoicesView.summary, symbol: "person.and.background.dotted")
                    }
                }

                ExperienceSection()

                Section {
                    Picker("Modell", selection: $engine) {
                        ForEach(AIEngine.allCases) { Text($0.label).tag($0) }
                    }
                    let local = LocalModel.status
                    Label(local.reason, systemImage: local.available ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(local.available ? .green : .orange)
                    #if os(macOS)
                    if LocalModelStore.isSupported { LocalBrainRow() }
                    #endif
                } header: { Text("Gehirn") } footer: {
                    Text("Automatisch: zuerst das Modell auf dem Gerät (offline, kostenlos), dann KIT KI-Toolbox, dann Claude. Fällt eins aus, übernimmt das nächste.")
                }

                Section {
                    TextField("Basis-URL", text: $kitURL)
                        .autocorrectionDisabled()
                    SecureField("API-Key", text: $kitKey)
                    HStack {
                        TextField("Modell-ID, z. B. GPT-OSS:120b", text: $kitModel)
                            .autocorrectionDisabled()
                        Button("Laden") { loadKitModels() }
                    }
                    if !kitModels.isEmpty {
                        Picker("Verfügbare Modelle", selection: $kitModel) {
                            ForEach(kitModels, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Toggle("Werkzeuge nutzen (Function Calling)", isOn: $kitTools)
                    if !kitMessage.isEmpty { Text(kitMessage).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("KIT KI-Toolbox") } footer: {
                    Text("Nur im KIT-Netz oder per VPN erreichbar. Key: ki-toolbox.scc.kit.edu → Einstellungen → Konto → „Create API Key“. Werkzeuge abschalten, falls das gewählte Modell kein Function Calling kann.")
                }

                Section {
                    SecureField("sk-ant-…", text: $apiKey)
                    Picker("Modell", selection: $modelID) {
                        Text("Claude Opus 5.5 (empfohlen)").tag("claude-opus-5-5")
                        Text("Claude Sonnet 5.5 (schneller)").tag("claude-sonnet-5-5")
                        Text("Claude Haiku 5.5 (am schnellsten)").tag("claude-haiku-5-5")
                    }
                } header: { Text("Claude") } footer: {
                    Text("API-Key von platform.claude.com. Wird nur in der Keychain gespeichert.")
                }

                Section {
                    Picker("Stimme", selection: $voiceID) {
                        Text(ThorstenVoice.isAvailable && !language.hasPrefix("en") ? "Automatisch (Thorsten)" : "Automatisch (beste)").tag("")
                        if ThorstenVoice.isAvailable && !language.hasPrefix("en") {
                            Text("Thorsten · natürlich, offline").tag(SpeechOutput.thorstenID)
                        }
                        #if os(macOS)
                        ForEach(cloneVoices) { v in Text("\(v.name) · eigene Stimme").tag(v.tag) }
                        #endif
                        ForEach(SpeechOutput.voices(for: language), id: \.identifier) { v in
                            Text("\(v.name) · \(SpeechOutput.qualityLabel(v))").tag(v.identifier)
                        }
                    }
                    .onChange(of: voiceID) { _, id in
                        if syncingVoice { syncingVoice = false; return }
                        Prefs.voiceID = id
                        #if os(macOS)
                        CloneVoiceServer.shared.prepareIfSelected()
                        #endif
                        testVoice()
                    }
                    Text(SpeechOutput.voiceSummary())
                        .font(.footnote.monospaced())
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Sprechtempo")
                            Spacer()
                            Text("\(Int((speechRate * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: $speechRate, in: 0.7...1.5, step: 0.05) {
                            Text("Sprechtempo")
                        } minimumValueLabel: { Image(systemName: "tortoise") } maximumValueLabel: { Image(systemName: "hare") } onEditingChanged: { editing in
                            if !editing { testVoice() }
                        }
                        .onChange(of: speechRate) { _, r in Prefs.speechRate = r }
                        Text("Grundtempo, von dem aus OSKAR je nach Stimmung etwas schneller oder ruhiger spricht.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Stimme testen") { testVoice() }
                    #if os(macOS)
                    NavigationLink("Eigene Stimmen …") { CloneVoiceSettingsView(voices: $cloneVoices, selected: $voiceID) }
                    #endif
                    Toggle("Antworten auf getippte Fragen vorlesen", isOn: $speakTypedReplies)
                    #if os(macOS)
                    Toggle("Musik leiser, während OSKAR spricht oder zuhört", isOn: $duckMusic)
                    if duckMusic {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Dann auf")
                                Spacer()
                                Text("\(duckLevel) % der Lautstärke").monospacedDigit().foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(get: { Double(duckLevel) }, set: { duckLevel = Int($0) }), in: 5...90, step: 5) {
                                Text("Musik beim Sprechen")
                            } minimumValueLabel: { Image(systemName: "speaker.wave.1") } maximumValueLabel: { Image(systemName: "speaker.wave.3") }
                            Text("Spotify und Apple Music werden sanft leiser und danach wieder lauter. Stellst du die Lautstärke in der Zeit selbst um, bleibt deine Einstellung.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    #endif
                    #if os(macOS)
                    Toggle("Mit Bluetooth-Kopfhörern über das Mac-Mikrofon zuhören", isOn: $builtInMicWithBluetooth)
                    Text("Verhindert, dass AirPods & Co. in den Headset-Modus wechseln – Musik bleibt in voller Lautstärke und Qualität.")
                        .font(.footnote).foregroundStyle(.secondary)
                    #endif
                    NavigationLink("Aussprache von Namen und Wörtern") { PronunciationView() }
                    NavigationLink("Gesprächsfluss (Tempo, Unterbrechen, „mhm“)") { ConversationFlowView() }
                    if SpeechOutput.onlyBasicVoices(for: language) && !SpeechOutput.useThorsten(for: language) {
                        Label("Nur einfache Stimmen installiert – lade eine bessere (kostenlos), siehe unten.",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } header: { Text("Stimme") } footer: {
                    Text(Self.voiceHelp)
                }

                Section {
                    TextField("Client-ID", text: $spotifyId)
                        .autocorrectionDisabled()
                    if spotifyLoggedIn {
                        Label("Mit Spotify verbunden – Autoplay aktiv", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("Von Spotify abmelden", role: .destructive) {
                            SpotifyAuth.shared.logout(); spotifyLoggedIn = false
                        }
                    } else {
                        Button("Bei Spotify anmelden") { spotifyLogin() }
                            .disabled(spotifyId.isEmpty)
                    }
                    if !spotifyMessage.isEmpty { Text(spotifyMessage).font(.footnote).foregroundStyle(.secondary) }
                    Toggle("Schwarm bewegt sich zur Song-Stimmung", isOn: $musicVisualizer)
                } header: { Text("Spotify") } footer: {
                    Text("Für automatisches Abspielen (Spotify Premium): auf developer.spotify.com eine App anlegen, als Redirect-URI \(SpotifyAuth.redirectURI) eintragen, „Web API“ aktivieren, Client-ID hier einfügen und anmelden. Damit OSKAR auch deine eigenen Playlists findet, melde dich nach dem Update einmal ab und wieder an. Für die Song-Stimmung fragt OSKAR das eingestellte Modell einmal pro Song nach Titel und Interpret.")
                }

                #if os(macOS)
                if DanceListener.available {
                    Section {
                        Toggle("Zum echten Ton tanzen", isOn: $danceToSound)
                            .onChange(of: danceToSound) { _, on in Prefs.danceToSound = on; DanceListener.shared.refresh() }
                        if danceToSound {
                            Text(DanceListener.shared.status).font(.footnote).foregroundStyle(.secondary)
                            Picker("Tanzstil", selection: $danceStyle) {
                                ForEach(DanceStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .onChange(of: danceStyle) { _, v in Prefs.danceStyle = v }
                            Text(danceStyle.detail).font(.footnote).foregroundStyle(.secondary)
                            Toggle("Specials: zusammenziehen und explodieren", isOn: $danceSpecials)
                                .onChange(of: danceSpecials) { _, v in Prefs.danceSpecials = v }
                            Toggle("Farben passend zur Stimmung", isOn: $danceColors)
                                .onChange(of: danceColors) { _, v in Prefs.danceColors = v }
                            VStack(alignment: .leading) {
                                Text("Feineinstellung: \(danceOffset > 0 ? "+" : "")\(Int(danceOffset)) ms")
                                Slider(value: $danceOffset, in: -200...500, step: 10)
                                    .onChange(of: danceOffset) { _, v in Prefs.danceOffset = Int(v) }
                            }
                        }
                    } header: { Text("Tanz") } footer: {
                        Text("OSKAR hört mit, was Spotify und Apple Music ausgeben, und tanzt dazu: Der Schwarm wogt im Takt als lebendige Kugel und windet sich in sich selbst, zieht sich vor Höhepunkten zusammen und explodiert beim Drop, selten wächst eine Figur daraus. Bewegungen und Farben richten sich nach der Stimmung des Songs; auf welche Art, wie stark und wie fein er sich windet, folgt Bass, Rhythmus, Gesang und Lautstärke. Kehrt ein Refrain wieder, kehrt auch seine Bewegung wieder; endet die Musik, wird er langsamer und ruht. Der Ton bleibt auf dem Mac, nur die letzten 12 Sekunden im Arbeitsspeicher, dazu bis zum nächsten Song ein grobes Klangbild seiner Teile. macOS fragt einmal um Erlaubnis und zeigt an, solange OSKAR mithört. Tanzt er mit Bluetooth-Kopfhörern zu früh, schieb den Regler nach rechts.")
                    }
                }
                #endif

                Section {
                    NavigationLink {
                        BriefingSettingsView()
                    } label: {
                        settingsRow("Inhalt und Musik", detail: briefingSummary, symbol: "sun.horizon")
                    }
                } header: { Text("Morning Briefing") }

                Section {
                    ringPicker("1. Klingeln", $ring1)
                    ringPicker("2. Klingeln", $ring2)
                    ringPicker("Ab dem 3. Klingeln", $ring3)
                } header: { Text("Wecktöne") } footer: {
                    Text("Das 1. Klingeln ist der Wecker selbst, ab dem 2. klingeln die SafeWake-Nachwecker. Antippen des Lautsprechers spielt den Ton an.")
                }

                Section {
                    Stepper(value: $safeWakeMinutes, in: 1...15) {
                        LabeledContent("Frist nach dem ersten Klingeln", value: safeWakeMinutes == 1 ? "1 Minute" : "\(safeWakeMinutes) Minuten")
                    }
                    #if os(iOS)
                    signalToggle(.steps, $swSteps)
                    signalToggle(.unlock, $swUnlock)
                    signalToggle(.charger, $swCharger)
                    signalToggle(.posture, $swPosture)
                    NavigationLink("Protokoll der letzten Abläufe") { SafeWakeLogView() }
                    Button("Mitteilung testen") {
                        if #available(iOS 26.0, *) { WakeCheck.requestNotificationPermission(); WakeCheck.postAwake(round: 0, walked: false) }
                    }
                    #else
                    NavigationLink("Protokoll der letzten Abläufe") { SafeWakeLogView() }
                    #endif
                } header: { Text("SafeWake") } footer: {
                    #if os(macOS)
                    Text("SafeWake schaltest du pro Wecker im Morning Briefing ein. Auf dem Mac giltst du als wach, sobald du nach dem Stoppen wirklich Tastatur oder Maus benutzt; der Klick auf „Stopp“ zählt nicht. Sonst klingelt ein Nachwecker, höchstens fünfmal.")
                    #else
                    if !(swSteps || swUnlock || swCharger || swPosture) {
                        Text("Ohne Signale kann SafeWake nichts erkennen und ist aus.").foregroundStyle(.orange)
                    } else {
                        Text("SafeWake schaltest du pro Wecker im Morning Briefing ein. Es erkennt nach dem Wecker, ob du wirklich aufgestanden bist, und meldet sich dann mit einer Mitteilung. Schritte allein reichen; Entsperren, Ladekabel und Handylage zählen nur zusammen – wer im Bett am Handy hängt, gilt nicht als wach. Die ersten Sekunden nach dem Wecker werden ignoriert, weil die Vibration selbst Bewegung erzeugt. Alles bleibt auf dem Gerät.")
                    }
                    #endif
                }

                #if os(macOS)
                Section {
                    Toggle("OSKAR darf den Mac bedienen", isOn: $computerControl)
                    Picker("Statusfenster in der Ecke", selection: $controlCorner) {
                        ForEach(ControlCorner.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: controlCorner) { ControlPanel.shared.demonstrate() }
                    .help("Zeigt, was OSKAR gerade tut, während eine andere App vorne ist. Von dort kannst du ihn auch stoppen.")
                    Picker("Schwarm auf dem Bildschirm", selection: $swarmStyle) {
                        ForEach(SwarmStyle.allCases) { Text($0.label).tag($0) }
                    }
                    .help("Der Schwarm zeigt, was OSKAR anklickt, tippt, scrollt und zieht. Bei „Bewegung reduzieren“ erscheint er am Ziel, statt zu fliegen.")
                    Toggle("OSKARs Browser beim Bedienen zeigen", isOn: $browserWatch)
                        .help("Ist OSKAR vorne, klappt sein Browser auf, sobald er auf einer Seite klickt oder schreibt, und danach wieder zu.")
                        .disabled(swarmStyle == .off)
                    Button("Schwarm vorführen") { SwarmOverlay.shared.demonstrate() }
                        .disabled(swarmStyle == .off)
                    Button("Berechtigungen anfragen") { MacControl.requestPermissions() }
                    Label(MacControl.hasAccessibility ? "Bedienungshilfen erlaubt" : "Bedienungshilfen fehlen – ist OSKAR in den Systemeinstellungen schon an, dort mit „–“ entfernen und neu hinzufügen",
                          systemImage: MacControl.hasAccessibility ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(MacControl.hasAccessibility ? .green : .orange)
                } header: { Text("Computersteuerung") } footer: {
                    Text("OSKAR bedient dann jede App selbstständig: Fenster lesen und bedienen (Bedienungshilfen), Menüs, Notizen durchsuchen und bearbeiten, AppleScript, Screenshots, Maus und Tastatur. Benötigt „Bedienungshilfen“ und „Bildschirmaufnahme“; beim ersten Zugriff auf eine App fragt macOS zusätzlich nach „Automation“.")
                }
                #endif

                Section {
                    Toggle("Gesichter verpixeln", isOn: $blurFaces)
                } header: { Text("Privatsphäre") } footer: {
                    Text("Macht beim Mitschauen Gesichter unkenntlich, bevor ein Bild ans KI-Modell geht. OSKAR kann dann nicht sehen, ob jemand zum Beispiel lächelt.")
                }

                Section {
                    LabeledContent("Höhe des Chats") {
                        HStack {
                            Slider(value: $chatHeight, in: 240...900, step: 20)
                            Text("\(Int(chatHeight)) pt").monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                        }
                    }
                    LabeledContent("Schriftgröße") {
                        HStack {
                            Slider(value: $chatFontSize, in: 11...26, step: 1)
                            Text("\(Int(chatFontSize)) pt").monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                        }
                    }
                    Picker("Schriftart", selection: $chatFontDesign) {
                        ForEach(ChatStyle.designs, id: \.key) { d in
                            Text(d.label).font(.system(.body, design: d.design)).tag(d.key)
                        }
                    }
                    Text("So sieht OSKARs Antwort aus – **fett**, *kursiv* und `Code`.")
                        .font(ChatStyle(size: chatFontSize, design: ChatStyle.design(chatFontDesign)).font())
                        .foregroundStyle(.secondary)
                    Button("Zurücksetzen") { chatHeight = 460; chatFontSize = 15; chatFontDesign = "default" }
                } header: { Text("Darstellung") } footer: {
                    Text("Gilt für den Chat-Verlauf und das Eingabefeld; Änderungen wirken sofort.")
                }

                Section {
                    NavigationLink { LessonsView() } label: {
                        Label("Gelernte Abläufe", systemImage: "graduationcap")
                    }
                    #if os(macOS)
                    NavigationLink { RoutinesView() } label: {
                        Label("Vorgeführte Abläufe", systemImage: "hand.point.up.left")
                    }
                    #endif
                } footer: {
                    Text("Nach längeren oder holprigen Aufgaben merkt sich OSKAR knappe Vorgehens-Regeln, damit es beim nächsten Mal schneller geht. Nur Abläufe, keine Inhalte – alles bleibt auf dem Gerät.")
                }

                Section {
                    Button { save(); showExportSheet = true } label: {
                        Label("Profil exportieren …", systemImage: "square.and.arrow.up")
                    }
                    Button { showImporter = true } label: {
                        Label("Profil importieren …", systemImage: "square.and.arrow.down")
                    }
                    if !transferMessage.isEmpty {
                        Text(transferMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text("Profil übertragen") } footer: {
                    Text("Nimmt alle Einstellungen, Persönlichkeit, Notizen über dich, Wecker und auf Wunsch die API-Schlüssel mit – verschlüsselt mit einem Passwort deiner Wahl. Die Offline-Stimme und heruntergeladene Daten bleiben auf dem Gerät.")
                }

                Section {
                    Button("Neues Gespräch", role: .destructive) { model.newConversation() }
                }
            }
            .formStyle(.grouped)
            .onAppear {
                // Nach Rückkehr aus den Unterseiten Zusammenfassungen auffrischen
                personaSummary = Self.personasSummary
                // OSKARs Persona-Seite ändert Modell, Gehirn und Stimme mit – sonst überschriebe save() das wieder
                modelID = Prefs.model
                engine = Prefs.engine
                if voiceID != Prefs.voiceID { syncingVoice = true; voiceID = Prefs.voiceID }
                factCount = Prefs.facts.count
                briefingSummary = BriefingSettingsView.summary
            }
            .navigationTitle("Einstellungen")
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { save(); dismiss() }
                }
            }
            #endif
        }
        .macSheetBar("Einstellungen") { save(); dismiss() }
        .sheet(isPresented: $showExportSheet) {
            ProfileExportSheet { file in
                exportFile = file
                showExporter = true
            }
        }
        .fileExporter(isPresented: $showExporter, document: exportFile, contentType: .json,
                      defaultFilename: "OSKAR-Profil.oskarprofile") { result in
            switch result {
            case .success: transferMessage = "Profil gespeichert. Auf dem anderen Gerät: Einstellungen → Profil importieren."
            case .failure(let e): transferMessage = "Export fehlgeschlagen: \(e.localizedDescription)"
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .data]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            importData = try? Data(contentsOf: url)
            importPassword = ""
            if importData != nil { askImportPassword = true } else { transferMessage = "Datei ließ sich nicht lesen." }
        }
        .alert("Profil-Passwort", isPresented: $askImportPassword) {
            SecureField("Passwort", text: $importPassword)
            Button("Importieren") { runImport() }
            Button("Abbrechen", role: .cancel) { importData = nil }
        } message: {
            Text("Das Passwort, mit dem das Profil exportiert wurde. Danach werden alle Einstellungen dieses Geräts überschrieben.")
        }
        .alert("Profil übernommen", isPresented: $importDone) {
            // Ohne Speichern schließen – sonst würden die alten Werte dieser Ansicht das Import-Ergebnis überschreiben
            Button("OK") { dismiss() }
        } message: {
            Text(transferMessage)
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    private func runImport() {
        guard let data = importData else { return }
        let pw = importPassword
        Task {
            do {
                let s = try await ProfileTransfer.importProfile(data, password: pw)
                let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateStyle = .medium; f.timeStyle = .short
                transferMessage = "\(s.settings) Einstellungen und \(s.secrets) Schlüssel übernommen"
                    + (s.device.isEmpty ? "" : " (von \(s.device)\(s.created.map { ", \(f.string(from: $0))" } ?? ""))") + "."
                    + (s.alarmsOff == 0 ? "" : s.alarmsOff == 1 ? " Ein mitgebrachter Wecker ist auf dem Mac ausgeschaltet; einschalten kannst du ihn im Morning Briefing."
                       : " \(s.alarmsOff) mitgebrachte Wecker sind auf dem Mac ausgeschaltet; einschalten kannst du sie im Morning Briefing.")
                importDone = true
            } catch {
                transferMessage = error.localizedDescription
            }
            importData = nil
        }
    }

    static var personasSummary: String {
        let n = Personas.custom.count
        return "OSKAR (\(Prefs.personality.summary))" + (n == 0 ? "" : n == 1 ? " + 1 weitere" : " + \(n) weitere")
    }

    private func save() {
        Keychain.set("anthropicKey", apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.set("spotifyClientId", spotifyId.trimmingCharacters(in: .whitespacesAndNewlines))
        Prefs.language = language
        Prefs.model = modelID
        Prefs.computerControl = computerControl
        Prefs.musicVisualizer = musicVisualizer
        Prefs.engine = engine
        Prefs.kitBaseURL = kitURL.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set("kitToolboxKey", kitKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Prefs.kitModel = kitModel.trimmingCharacters(in: .whitespacesAndNewlines)
        Prefs.kitToolsEnabled = kitTools
    }

    private func signalToggle(_ s: WakeSignal, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title)
                    Text(s.detail).font(.caption).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: s.symbol) }
        }
    }

    private func ringPicker(_ title: String, _ value: Binding<String>) -> some View {
        HStack {
            Picker(title, selection: value) {
                ForEach(AlarmSound.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Button {
                SoundPreview.play(AlarmSound(rawValue: value.wrappedValue) ?? .standard)
            } label: {
                Image(systemName: "speaker.wave.2")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(title) anhören")
        }
        .onChange(of: value.wrappedValue) { _, new in
            SoundPreview.play(AlarmSound(rawValue: new) ?? .standard)
            // Wecker mit dem neuen Ton neu stellen
            #if os(iOS)
            if title.hasPrefix("1."), #available(iOS 26.0, *) { Task { await MorningAlarmScheduler.rescheduleAll() } }
            #else
            if title.hasPrefix("1.") { MacAlarms.shared.refreshNotices() }
            #endif
        }
    }

    private func settingsRow(_ title: String, detail: String, symbol: String) -> some View {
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

    private func testVoice() {
        Task { await SpeechOutput.shared.speak(language.hasPrefix("en")
            ? "Hi, I'm OSKAR. Ready when you are."
            : "Hallo, ich bin OSKAR. [freude] Schön, dass du da bist! [neutral] So klinge ich in diesem Tempo – sag Bescheid, wenn ich schneller oder ruhiger sprechen soll.") }
    }

    #if os(macOS)
    private static let voiceHelp = "Bessere Stimmen kostenlos laden: Systemeinstellungen → Bedienungshilfen → Gesprochene Inhalte → Systemstimme → Stimmen verwalten → Deutsch → z. B. „Anna (Premium)“, „Helena (Erweitert)“ oder „Martin (Erweitert)“. Danach OSKAR neu öffnen."
    #else
    private static let voiceHelp = "Bessere Stimmen kostenlos laden: Einstellungen → Bedienungshilfen → Gesprochene Inhalte → Stimmen → Deutsch → z. B. „Anna (Premium)“, „Helena (Erweitert)“ oder „Martin (Erweitert)“. Danach OSKAR neu öffnen."
    #endif

    private func spotifyLogin() {
        Keychain.set("spotifyClientId", spotifyId.trimmingCharacters(in: .whitespacesAndNewlines))
        spotifyMessage = ""
        Task {
            do {
                try await SpotifyAuth.shared.login()
                spotifyLoggedIn = true
            } catch {
                spotifyMessage = error.localizedDescription
            }
        }
    }

    private func loadKitModels() {
        kitMessage = "Lade Modelle …"
        Task {
            do {
                kitModels = try await KitToolboxAgent.availableModels(baseURL: kitURL, key: kitKey)
                kitMessage = kitModels.isEmpty ? "Keine Modelle gefunden." : "\(kitModels.count) Modelle gefunden."
                if kitModel.isEmpty, let first = kitModels.first { kitModel = first }
            } catch {
                kitMessage = "Nicht erreichbar – KIT-Netz oder VPN aktiv?"
            }
        }
    }
}

/// Was SafeWake zuletzt erkannt hat – Zeile für Zeile.
private struct SafeWakeLogView: View {
    @State private var lines = SafeWakeLog.lines.reversed() as [String]
    var body: some View {
        List {
            if lines.isEmpty {
                Text("Noch kein SafeWake-Ablauf aufgezeichnet.").foregroundStyle(.secondary)
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                Text(l).font(.footnote.monospacedDigit()).textSelection(.enabled)
            }
        }
        .navigationTitle("SafeWake-Protokoll")
        .toolbar {
            Button("Leeren", role: .destructive) { SafeWakeLog.clear(); lines = [] }.disabled(lines.isEmpty)
        }
    }
}

/// Export: was mitkommt und mit welchem Passwort verschlüsselt wird.
private struct ProfileExportSheet: View {
    let onReady: (ProfileFile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var options = ProfileTransfer.Options()
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var error = ""
    @State private var working = false

    private var valid: Bool { password.count >= 6 && password == repeatPassword }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("API-Schlüssel und Zugangsdaten", isOn: $options.secrets)
                    Toggle("Spotify-Anmeldung", isOn: $options.spotifyLogin)
                } header: { Text("Mitnehmen") } footer: {
                    Text("Einstellungen, Persönlichkeit, Notizen und Wecker kommen immer mit. Die Spotify-Anmeldung nur zum Umziehen mitnehmen: Spotify erneuert sie beim Benutzen, danach ist das andere Gerät abgemeldet.")
                }
                Section {
                    SecureField("Passwort (mind. 6 Zeichen)", text: $password)
                    SecureField("Passwort wiederholen", text: $repeatPassword)
                } header: { Text("Verschlüsselung") } footer: {
                    Text(error.isEmpty ? "Ohne dieses Passwort lässt sich das Profil nicht öffnen – auch nicht von OSKAR. Gut merken." : error)
                        .foregroundStyle(error.isEmpty ? Color.secondary : Color.orange)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Profil exportieren")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Exportieren", action: export).disabled(!valid || working) }
            }
            #endif
            .macSheetBar("Profil exportieren", doneLabel: "Exportieren", doneDisabled: !valid || working,
                         cancel: { dismiss() }, done: export)
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 380)
        #endif
    }

    private func export() {
        working = true
        let pw = password, opts = options
        Task {
            do {
                #if os(macOS)
                let skip = PhoneAlarms.shared.waitingIDs
                #else
                let skip: Set<UUID> = []
                #endif
                let data = try await Task.detached { try ProfileTransfer.export(password: pw, options: opts, skipAlarms: skip) }.value
                dismiss()
                try? await Task.sleep(for: .milliseconds(400)) // Sheet erst schließen, dann Speichern-Dialog
                onReady(ProfileFile(data: data))
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}
