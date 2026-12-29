import AVFoundation
import SwiftUI

/// Nimmt kurz auf und macht daraus einen Stimmabdruck – zum Anlernen oder zum Ausprobieren. Die Aufnahme wird danach verworfen.
@MainActor
@Observable
final class VoiceEnrollment: Identifiable {
    enum Purpose: Equatable { case learn(name: String, id: UUID?), probe }
    enum Phase: Equatable { case starting, listening, checking, done(String), failed(String) }

    let purpose: Purpose
    private(set) var phase = Phase.starting
    private(set) var level = 0.0
    /// Anteil der benötigten Sprechzeit, 0…1.
    private(set) var progress = 0.0

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let tape = Tape()
    @ObservationIgnored private var run: Task<Void, Never>?

    /// Sekunden Sprache (ohne Pausen).
    private var needed: Double { purpose == .probe ? 3 : 12 }

    init(_ purpose: Purpose) { self.purpose = purpose }

    func start() {
        guard run == nil else { return }
        WakeWord.shared.blocked = true
        SpeechOutput.shared.stop()
        SpeechInput.shared.cancel()
        run = Task {
            guard await SpeechInput.requestPermissions() else { return fail("Zugriff aufs Mikrofon fehlt.") }
            // „Hey Oskar“ gibt das Mikrofon beim nächsten Takt frei
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            do { try open() } catch { return fail("Mikrofon ließ sich nicht starten.") }
            phase = .listening
            let began = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                let now = tape.state
                level = now.level
                progress = min(1, now.speech / needed)
                if progress >= 1 { break }
                if Date().timeIntervalSince(began) > (purpose == .probe ? 20 : 60) {
                    return fail("Zu wenig gehört. Sprich etwas näher am Mikrofon.")
                }
            }
            guard !Task.isCancelled else { return }
            phase = .checking
            let audio = tape.samples
            close()
            await evaluate(audio)
        }
    }

    func cancel() {
        run?.cancel()
        close()
        WakeWord.shared.blocked = false
    }

    private func open() throws {
        #if os(iOS)
        // Wie beim normalen Zuhören, damit der Abdruck zum späteren Klang passt
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
        let engine = AVAudioEngine()
        let input = engine.inputNode
        #if os(macOS)
        MicChoice.apply(to: input.audioUnit)
        #endif
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CancellationError() }
        let tape = tape
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in tape.append(buffer) }
        self.engine = engine
        engine.prepare()
        try engine.start()
    }

    private func close() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        level = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func fail(_ text: String) {
        close()
        phase = .failed(text)
    }

    private func evaluate(_ audio: [Float]) async {
        let result = await Task.detached(priority: .userInitiated) { Self.print(of: audio) }.value
        guard !Task.isCancelled else { return }
        guard let result else { return fail("Die Stimmerkennung ließ sich nicht laden.") }
        switch purpose {
        case .probe:
            phase = .done(KnownVoices.shared.name(of: result.print).map { "Erkannt: \($0)" } ?? "Keine bekannte Stimme erkannt")
        case .learn(let name, let id):
            guard result.steady else {
                return fail("Das klang nicht durchgehend nach einer Person. Bitte allein und in ruhiger Umgebung noch einmal.")
            }
            do {
                try KnownVoices.shared.learn(result.print, name: name, id: id)
                phase = .done("OSKAR kennt jetzt die Stimme von \(name).")
            } catch {
                phase = .failed("Speichern hat nicht geklappt: \(error.localizedDescription)")
            }
        }
    }

    /// Abdruck der ganzen Aufnahme. `steady`: Klingen alle Abschnitte nach derselben Person?
    nonisolated static func print(of audio: [Float]) -> (print: [Float], steady: Bool)? {
        let speech = SpeakerTimeline.speech(in: audio)
        guard let whole = SpeakerModel.shared.embedding(speech) else { return nil }
        let part = Int(SpeakerModel.rate * 3)
        let parts = stride(from: 0, through: speech.count - part, by: part).compactMap {
            SpeakerModel.shared.embedding(Array(speech[$0..<($0 + part)])).map { SpeakerModel.similarity($0, whole) }
        }
        return (whole, (parts.min() ?? 1) >= 0.5)
    }

    /// Vom Audio-Thread beschrieben.
    private final class Tape: @unchecked Sendable {
        private let lock = NSLock()
        private var converter: AVAudioConverter?
        private var audio: [Float] = []
        private var floor: Float = 1
        private var speech = 0.0
        private var level: Float = 0

        var samples: [Float] { lock.withLock { audio } }
        var state: (level: Double, speech: Double) { lock.withLock { (Double(min(1, sqrt(level) * 3)), speech) } }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            guard let new = SpeakerTimeline.mono16k(buffer, &converter), !new.isEmpty else { return }
            audio += new
            level = sqrt(new.reduce(0) { $0 + $1 * $1 } / Float(new.count))
            floor = min(floor * 1.002, max(level, 0.0003))
            if level > max(0.0015, floor * 3) { speech += Double(new.count) / SpeakerModel.rate }
        }
    }
}

/// Einstellungen → Bekannte Stimmen: anlernen, andere ausblenden, auf Wunsch nur auf diese hören.
struct KnownVoicesView: View {
    @State private var store = KnownVoices.shared
    @State private var filter = Prefs.voiceFilter
    @State private var only = Prefs.voiceOnly
    @State private var naming = false
    @State private var renaming: KnownVoice?
    @State private var name = ""
    @State private var enrollment: VoiceEnrollment?
    @State private var removing: KnownVoice?
    @State private var problem = ""

    var body: some View {
        Form {
            if SpeakerModel.isAvailable {
                voices
                control
            } else {
                Section {
                    Label("Modell zur Stimmerkennung fehlt", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } footer: { Text("Einmal Tools/fetch-speaker-id.sh ausführen und OSKAR neu bauen.") }
                // Sonst ließe sich „nur bekannte Stimmen“ nicht mehr ausschalten
                if only { control }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Bekannte Stimmen")
        .alert("Wessen Stimme?", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Weiter") { begin(.learn(name: trimmed.isEmpty ? "Ich" : trimmed, id: nil)) }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Danach liest die Person etwa 15 Sekunden lang einen kurzen Text vor.") }
        .alert("Umbenennen", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
            TextField("Name", text: $name)
            Button("Sichern") { if let v = renaming, !trimmed.isEmpty { attempt { try store.rename(v.id, to: trimmed) } } }
            Button("Abbrechen", role: .cancel) {}
        }
        .confirmationDialog("Stimme von \(removing?.name ?? "") löschen?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
                            titleVisibility: .visible) {
            Button("Löschen", role: .destructive) {
                if let v = removing { attempt { try store.remove(v.id) } }
                only = Prefs.voiceOnly
            }
        } message: {
            if only, store.voices.count == 1 { Text("Danach hört OSKAR wieder auf alle Stimmen.") }
        }
        .sheet(item: $enrollment) { e in VoiceEnrollmentView(model: e) { enrollment = nil } }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var voices: some View {
        Section {
            ForEach(store.voices) { voice in
                HStack {
                    Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.name)
                        Text(detail(voice)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button("Weiter anlernen", systemImage: "waveform.badge.plus") { begin(.learn(name: voice.name, id: voice.id)) }
                        Button("Umbenennen", systemImage: "pencil") { name = voice.name; renaming = voice }
                        Button("Löschen", systemImage: "trash", role: .destructive) { removing = voice }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Optionen für \(voice.name)")
                }
            }
            Button("Stimme hinzufügen", systemImage: "plus") { name = ""; naming = true }
            if !store.voices.isEmpty {
                Button("Ausprobieren", systemImage: "waveform.badge.magnifyingglass") { begin(.probe) }
            }
            if !problem.isEmpty { Text(problem).font(.footnote).foregroundStyle(.orange) }
        } footer: {
            Text("Gespeichert wird nur ein Stimmabdruck auf diesem Gerät, keine Aufnahme. Klappt die Erkennung an einem anderen Ort oder Mikrofon schlechter, dort „Weiter anlernen“ wählen.")
        }
    }

    private var control: some View {
        Section {
            Toggle("Andere Stimmen ausblenden", isOn: Binding { filter || only } set: { filter = $0; Prefs.voiceFilter = $0 })
                .disabled(store.voices.isEmpty || only)
            Toggle("Nur auf bekannte Stimmen hören", isOn: $only)
                .disabled(store.voices.isEmpty && !only)
                .onChange(of: only) { _, v in Prefs.voiceOnly = v }
        } header: { Text("Zuhören") } footer: { Text(footer) }
    }

    private var footer: String {
        var text = "Ausblenden: Sprichst du, während andere reden oder der Fernseher läuft, zählt nur, was du sagst. Reden zwei genau gleichzeitig, kann trotzdem etwas durcheinandergeraten.\n\nNur bekannte Stimmen: Alle anderen können OSKAR per Sprache nicht steuern, auch nicht mit „Hey Oskar“. "
        #if os(macOS)
        text += "Einen klingelnden Wecker darf weiterhin jeder ausmachen. Das Gespräch läuft dann ohne Haru, weil Haru Stimmen nicht unterscheiden kann. "
        #endif
        return text + "Das ist kein Schloss: Eine Aufnahme oder gute Nachahmung deiner Stimme kann durchkommen."
    }

    private func detail(_ voice: KnownVoice) -> String {
        voice.model == SpeakerModel.id ? (voice.prints.count == 1 ? "Einmal angelernt" : "\(voice.prints.count)-mal angelernt") : "Bitte neu anlernen"
    }

    private func begin(_ purpose: VoiceEnrollment.Purpose) {
        problem = ""
        enrollment = VoiceEnrollment(purpose)
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change(); problem = "" } catch { problem = "Speichern hat nicht geklappt: \(error.localizedDescription)" }
    }

    /// Kurzfassung für die Zeile in den Einstellungen.
    static var summary: String {
        let n = KnownVoices.shared.voices.count
        let count = n == 1 ? "1 Stimme" : "\(n) Stimmen"
        switch KnownVoices.shared.mode {
        case .only: return "\(count) – OSKAR hört nur darauf"
        case .filter: return "\(count) – blendet andere aus"
        case .off: return n == 0 ? "Keine" : "\(count) – aus"
        }
    }
}

struct VoiceEnrollmentView: View {
    @State var model: VoiceEnrollment
    var onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        VStack(spacing: 20) {
            Text(title).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
            ZStack {
                Circle().stroke(.secondary.opacity(0.2), lineWidth: 6)
                Circle().trim(from: 0, to: model.progress)
                    .stroke(glow, style: .init(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: symbol)
                    .font(.system(size: 40))
                    .foregroundStyle(tint)
                    .scaleEffect(reduceMotion ? 1 : 1 + model.level * 0.35)
            }
            .frame(width: 130, height: 130)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.level)
            .animation(reduceMotion ? nil : .linear(duration: 0.15), value: model.progress)
            .accessibilityElement()
            .accessibilityLabel("Fortschritt")
            .accessibilityValue("\(Int(model.progress * 100)) Prozent")
            Text(message)
                .font(isPrompt ? .title3 : .callout)
                .foregroundStyle(isPrompt ? .primary : .secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 60)
            switch model.phase {
            case .done:
                Button("Fertig", action: onClose).keyboardShortcut(.defaultAction)
            case .failed:
                HStack {
                    Button("Schließen", action: onClose).keyboardShortcut(.cancelAction)
                    Button("Noch einmal") {
                        model.cancel()
                        model = VoiceEnrollment(model.purpose)
                        model.start()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            default:
                Button("Abbrechen", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        #if os(macOS)
        .frame(width: 440)
        #else
        .presentationDetents([.large])
        #endif
        .onAppear { model.start() }
        .onDisappear { model.cancel() }
    }

    private var isPrompt: Bool { model.phase == .listening && model.purpose != .probe }

    private var title: String {
        switch model.phase {
        case .starting: "Mikrofon startet …"
        case .listening: model.purpose == .probe ? "Sag etwas" : "Lies bitte laut vor"
        case .checking: "Einen Moment …"
        case .done: model.purpose == .probe ? "Ergebnis" : "Fertig"
        case .failed: "Das hat nicht geklappt"
        }
    }

    private var message: String {
        switch model.phase {
        case .starting, .checking: " "
        case .listening:
            model.purpose == .probe
                ? "Ein, zwei Sätze reichen."
                : "„Hallo Oskar, das ist meine Stimme. Morgens trinke ich gern einen Kaffee und plane in Ruhe den Tag. Am Wochenende geht es vielleicht an den See, wenn das Wetter schön bleibt. Stell mir bitte einen Wecker auf halb sieben und spiel danach etwas ruhige Musik. Wie warm wird es eigentlich am Freitag?“"
        case .done(let text), .failed(let text): text
        }
    }

    private var symbol: String {
        switch model.phase {
        case .done: "checkmark"
        case .failed: "exclamationmark.triangle"
        default: "mic.fill"
        }
    }

    private var tint: Color {
        switch model.phase {
        case .done: .green
        case .failed: .orange
        default: glow
        }
    }
}
