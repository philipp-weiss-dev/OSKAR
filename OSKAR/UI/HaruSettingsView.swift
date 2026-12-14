#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Einstellungen → Gesprächsmodus mit Haru: Full-Duplex-Sprachmodell (lokal) statt Hören-Antworten-Schleife.
struct HaruSettingsView: View {
    @State private var server = HaruServer.shared
    @State private var enabled = Prefs.haruEnabled
    @State private var path = Prefs.haruPath
    @State private var int8 = Prefs.haruInt8
    @State private var voicePath = Prefs.haruVoicePath
    @State private var guidance = Prefs.haruGuidance
    @State private var silence = Prefs.haruSilenceTimeout
    @State private var idle = Prefs.haruIdleMinutes
    @State private var speakFirst = Prefs.haruSpeakFirst
    @State private var hybrid = Prefs.haruHybrid
    @State private var install = HaruServer.install()
    @State private var testing = false
    @State private var testResult = ""
    @State private var showLog = false

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        Form {
            Section {
                Toggle("Gesprächsmodus mit Haru (Full-Duplex, lokal)", isOn: $enabled)
                    .onChange(of: enabled) { _, v in Prefs.haruEnabled = v }
                    .disabled(!install.ready && !enabled)
            } footer: {
                Text("Haru hört zu und spricht gleichzeitig – mit „mhm“, Unterbrechen und Lachen wie im echten Gespräch. Haru plaudert nur: Werkzeuge wie Timer, Musik oder Nachrichten kann es nicht benutzen. Sag dafür „Oskar, …“ mit deinem Auftrag – dann übernimmt der normale Assistent. „Danke, das war's“ beendet das Gespräch.")
            }

            Section {
                LabeledContent("Ordner") {
                    HStack {
                        Text(path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("Wählen …") { chooseFolder() }
                    }
                }
                status("Python-Umgebung (haru_mlx/.venv)", ok: install.venv)
                status("Paket haru_mlx", ok: install.hasPackage)
                if let ckpt = install.checkpoint {
                    status("Modell geladen: \(ckpt.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)", ok: true)
                } else {
                    Label("Modell noch nicht geladen – kommt beim ersten Start (~10 GB)", systemImage: "arrow.down.circle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                Toggle("8-Bit-Modell (weniger Speicher, schneller)", isOn: $int8)
                    .onChange(of: int8) { _, v in Prefs.haruInt8 = v }
                HStack {
                    Button(testing ? "Teste …" : "Server testen") { test() }
                        .disabled(testing || !install.ready)
                    if server.isUp {
                        Button("Server stoppen") { server.stop() }
                    }
                    Spacer()
                    Text(server.phaseText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !testResult.isEmpty {
                    Text(testResult).font(.footnote.monospaced()).textSelection(.enabled)
                        .foregroundStyle(testResult.hasPrefix("Fehler") ? .orange : .primary)
                }
                if !server.logTail.isEmpty {
                    DisclosureGroup("Ausgabe des Servers", isExpanded: $showLog) {
                        Text(server.logTail.suffix(25).joined(separator: "\n"))
                            .font(.caption2.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } header: { Text("Installation") } footer: {
                Text("Der erste Start lädt das Modell und dauert einige Minuten. Danach bleibt der Server zwischen Gesprächen warm.")
            }

            Section {
                Picker("Stimme", selection: Binding(get: { voicePath.isEmpty ? 0 : 1 },
                                                    set: { v in if v == 0 { setVoice("") } else { chooseVoice() } })) {
                    Text("OSKAR-Stimme verwenden").tag(0)
                    Text("Eigene Stimmprobe").tag(1)
                }
                .pickerStyle(.radioGroup)
                if voicePath.isEmpty {
                    LabeledContent("Aktuell", value: HaruVoice.currentVoice(language: HaruPersona.preferredLanguage()).label)
                    Button("OSKAR-Stimme neu erzeugen") { HaruVoice.clearCache() }
                        .help("Nach einem Stimmwechsel: Die Stimmprobe wird beim nächsten Gespräch neu gerendert.")
                } else {
                    LabeledContent("Datei") {
                        HStack {
                            Text((voicePath as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Button("Ändern …") { chooseVoice() }
                        }
                    }
                }
            } header: { Text("Stimme") } footer: {
                Text("Haru spricht mit der Stimme einer Probe (3 Sekunden bis 3 Minuten, nur eine Person, ohne Musik). Standard: OSKARs eigene Stimme, einmal kurz gerendert. Nutze nur Stimmen, für die du die Rechte hast – deine eigene oder eine mit Erlaubnis.")
            }

            Section {
                LabeledContent("Guidance") {
                    HStack {
                        Slider(value: $guidance, in: 1...2, step: 0.1).frame(width: 180)
                        Text(String(format: "%.1f", guidance)).monospacedDigit().frame(width: 30)
                    }
                }
                .onChange(of: guidance) { _, v in Prefs.haruGuidance = v }
                .help("Höher = hält sich enger an Charakter und Stimme, niedriger = freier und lebendiger. Standard 1,5.")
                LabeledContent("Ende nach Stille") {
                    HStack(spacing: 8) {
                        Text(Prefs.durationText(Int(silence))).monospacedDigit()
                        Stepper("", value: $silence, in: 15...600, step: silence < 60 ? 15 : 30).labelsHidden()
                    }
                }
                .onChange(of: silence) { _, v in Prefs.haruSilenceTimeout = v }
                LabeledContent("Server beenden nach") {
                    HStack(spacing: 8) {
                        Text("\(idle) min ohne Gespräch").monospacedDigit()
                        Stepper("", value: $idle, in: 1...120).labelsHidden()
                    }
                }
                .onChange(of: idle) { _, v in Prefs.haruIdleMinutes = v }
                Toggle("Haru eröffnet das Gespräch", isOn: $speakFirst)
                    .onChange(of: speakFirst) { _, v in Prefs.haruSpeakFirst = v }
                Toggle("Aufträge im Gespräch erledigen (Haru sagt das Ergebnis)", isOn: $hybrid)
                    .onChange(of: hybrid) { _, v in Prefs.haruHybrid = v }
                Text("Sagst du im Gespräch etwas wie „stell einen Timer“ oder „wie wird das Wetter?“, erledigt OSKAR das im Hintergrund und Haru sagt das Ergebnis – ohne dass das Gespräch endet. Braucht den OSKAR-Patch aus Tools/haru/setup.sh.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Gespräch") }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Voraussetzungen: Mac mit Apple-Chip, mindestens 16 GB Arbeitsspeicher, rund 10 GB freier Platz, Python 3.10 oder neuer.")
                    Text("Einrichten im Terminal (aus dem OSKAR-Ordner):")
                    Text("Tools/haru/setup.sh ~/Haru")
                        .font(.callout.monospaced()).textSelection(.enabled)
                        .padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    Text("Das Skript klont Haru, legt die Python-Umgebung an und lädt auf Wunsch das Modell vorab. Danach oben den Ordner wählen und „Server testen“.")
                    Text("Kopfhörer empfohlen: OSKAR unterdrückt das Echo der Lautsprecher, ganz perfekt ist das aber nie – und Kopfhörer sind schneller.")
                    Text("Haru-4B von higurashi, Lizenz Apache-2.0. Läuft komplett auf diesem Mac.")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
            } header: { Text("Einrichtung") }
        }
        .formStyle(.grouped)
        .navigationTitle("Haru")
        .onAppear { install = HaruServer.install() }
    }

    private func status(_ label: String, ok: Bool) -> some View {
        Label(label, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle")
            .font(.footnote)
            .foregroundStyle(ok ? .green : .orange)
    }

    private func test() {
        testing = true
        testResult = ""
        Task {
            testResult = await server.test(language: HaruPersona.preferredLanguage())
            testing = false
            install = HaruServer.install()
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        panel.message = "Ordner des geklonten Haru-Repos (enthält haru_mlx)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Prefs.haruPath = url.path
        path = Prefs.haruPath
        install = HaruServer.install()
    }

    private func chooseVoice() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        panel.message = "Stimmprobe: 3 Sekunden bis 3 Minuten, eine Person"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setVoice(url.path)
    }

    private func setVoice(_ p: String) {
        Prefs.haruVoicePath = p
        voicePath = p
    }
}
#endif
