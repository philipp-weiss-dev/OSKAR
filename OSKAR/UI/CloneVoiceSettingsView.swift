#if os(macOS)
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Eigene Stimmen anlegen (aufnehmen oder Datei wählen), wählen, probehören und löschen.
struct CloneVoiceSettingsView: View {
    @Binding var voices: [CloneVoice]
    @Binding var selected: String
    @State private var server = CloneVoiceServer.shared
    @State private var name = ""
    @State private var consent = false
    @State private var recorder: AVAudioRecorder?
    @State private var recordStart: Date?
    @State private var recorded: URL?
    @State private var importing = false
    @State private var error: String?
    @State private var tick = Date()
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                LabeledContent("Stimm-Server", value: CloneVoiceServer.isInstalled ? server.phaseText : "nicht installiert")
                if !CloneVoiceServer.isInstalled {
                    Text("Einmalig im Terminal: sh Tools/voice/setup.sh (lädt mlx-audio und das Stimm-Modell, ca. 3 GB).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Die Stimme wird lokal auf diesem Mac erzeugt (Chatterbox, Open Source). Aufnahmen und Texte verlassen den Mac nicht. Bis der Server bereit ist, spricht OSKAR mit der normalen Stimme.")
            }

            Section("Meine Stimmen") {
                if voices.isEmpty { Text("Noch keine eigene Stimme.").foregroundStyle(.secondary) }
                ForEach(voices) { v in
                    HStack {
                        Image(systemName: selected == v.tag ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected == v.tag ? Color.accentColor : .secondary)
                        VStack(alignment: .leading) {
                            Text(v.name)
                            Text("Einverständnis bestätigt am \(v.consentAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Original") { NSSound(contentsOf: v.file, byReference: true)?.play() }
                        Button("Verwenden") { selected = v.tag }.disabled(selected == v.tag)
                        Button(role: .destructive) {
                            if selected == v.tag { selected = "" }
                            CloneVoice.remove(v); voices = CloneVoice.all()
                        } label: { Image(systemName: "trash") }
                    }
                }
            }

            Section {
                TextField("Name der Stimme", text: $name)
                Text(CloneVoice.readingText)
                    .font(.callout).padding(10)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    if let start = recordStart {
                        Button { stopRecording() } label: { Label("Stopp", systemImage: "stop.circle.fill") }
                            .tint(.red)
                        Text(String(format: "%.0f s", tick.timeIntervalSince(start))).monospacedDigit()
                        if tick.timeIntervalSince(start) < 10 { Text("– mindestens 10 s").foregroundStyle(.secondary) }
                    } else {
                        Button { startRecording() } label: { Label(recorded == nil ? "Aufnehmen" : "Neu aufnehmen", systemImage: "mic.circle") }
                        Button("Datei wählen …") { importing = true }
                        if let recorded {
                            Button("Anhören") { NSSound(contentsOf: recorded, byReference: true)?.play() }
                        }
                    }
                }
                Toggle("Das ist meine eigene Stimme, oder die Person hat mir erlaubt, ihre Stimme so zu verwenden.", isOn: $consent)
                Button("Stimme anlegen") { create() }
                    .disabled(!consent || recorded == nil || recordStart != nil)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } header: { Text("Neue Stimme") } footer: {
                Text("Lies den Text oben in ruhiger Umgebung natürlich vor (10–30 Sekunden) – oder wähle eine saubere Aufnahme ohne Musik und mit nur einer Person. Stimmen anderer nur mit deren Einverständnis, keine Promis.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Eigene Stimmen")
        .onReceive(timer) { now in
            tick = now
            if let start = recordStart, now.timeIntervalSince(start) >= 35 { stopRecording() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result {
                recorded = url
                if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
            }
        }
        .onDisappear { recorder?.stop() }
    }

    private func startRecording() {
        error = nil
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-voice-take.caf")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            DispatchQueue.main.async {
                guard ok else { error = "Kein Zugriff aufs Mikrofon (Systemeinstellungen → Datenschutz → Mikrofon)."; return }
                do {
                    let r = try AVAudioRecorder(url: url, settings: settings)
                    guard r.record() else { error = "Aufnahme ließ sich nicht starten."; return }
                    recorder = r; recordStart = Date(); recorded = nil
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func stopRecording() {
        guard let r = recorder else { return }
        r.stop()
        recorder = nil; recordStart = nil
        recorded = r.url
    }

    private func create() {
        guard let source = recorded else { return }
        do {
            let v = try CloneVoice.add(name: name, from: source)
            voices = CloneVoice.all()
            selected = v.tag
            name = ""; consent = false; recorded = nil; error = nil
        } catch { self.error = error.localizedDescription }
    }
}
#endif
