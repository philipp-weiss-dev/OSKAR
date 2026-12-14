#if os(macOS)
import SwiftUI
import CoreML
import AppKit
import SilentSpeechKit

/// Passt das englische Lippenlese-Modell an die eigenen Lippen an: Trainingssätze lautlos aufnehmen, dann auf dem Mac
/// nachtrainieren (Tools/avsr/personalize.py, PyTorch auf der Mac-GPU). Das Ergebnis wird nur übernommen, wenn es bei
/// unbekannten Sätzen (den Messungen) weniger Fehler macht als das Original.
struct LipTrainView: View {
    @Environment(AppModel.self) private var model
    @State private var trainer = LipTrainer.shared
    @AppStorage("usePersonalLip") private var usePersonal = true

    @State private var recording = false
    @State private var phase = ""
    @State private var level: Float = 0
    @State private var sentence = ""
    @State private var sessionCount = 0
    @State private var message = ""
    @State private var task: Task<Void, Never>?
    @State private var skipping = false
    @State private var recorded = LipTrainer.recordedCount()

    private var silent: SilentSpeech { model.silent }
    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        Form {
            Section {
                LabeledContent("Aufgenommene Sätze", value: "\(recorded)")
                if recording {
                    VStack(spacing: 10) {
                        CameraPreview(session: silent.listener.session)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Text("Lautlos sprechen (\(sessionCount + 1). in dieser Runde):").font(.footnote).foregroundStyle(.secondary)
                        Text(sentence).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                        Text(phase).font(.callout)
                        ProgressView(value: Double(level)).tint(glow)
                        HStack {
                            Button("Überspringen") { skipping = true; silent.listener.cancel() }
                            Spacer()
                            Button("Pause", role: .cancel) { stopRecording() }
                        }
                    }
                    .padding(.vertical, 6)
                } else {
                    Button { startRecording() } label: { Label("Sätze aufnehmen", systemImage: "record.circle") }
                        .disabled(trainer.running)
                }
                if !message.isEmpty { Text(message).font(.footnote) }
            } header: { Text("1. Aufnehmen") } footer: {
                Text("Wie bei der Messung: frontal in die Kamera, kurz still, Satz lautlos sprechen, still. Jederzeit pausieren – es zählt jede Aufnahme. Gut sind 100–200 Sätze (je ~10 s); schon 50 helfen spürbar. Die Sätze der Messung werden nie trainiert, damit die Messung ehrlich bleibt.")
            }

            Section {
                if trainer.running {
                    HStack { ProgressView().controlSize(.small); Text(trainer.status).font(.callout) }
                    Button("Training abbrechen", role: .destructive) { trainer.cancel() }
                } else {
                    Button { trainer.start(model: model) } label: { Label("Modell anpassen", systemImage: "cpu") }
                        .disabled(recording || recorded < 20)
                    if !trainer.status.isEmpty { Text(trainer.status).font(.footnote) }
                }
            } header: { Text("2. Anpassen") } footer: {
                Text("Trainiert auf dem Mac (Grafikchip), etwa 2 Minuten pro 10 Sätze; der Mac bleibt benutzbar. Danach prüft OSKAR an deinen Messungen und übernimmt das Modell nur, wenn es besser liest. Mach vorher mindestens eine Messung. Braucht den OSKAR-Projektordner mit Tools/avsr und der Python-Umgebung.")
            }

            Section {
                Toggle("Persönliches Modell verwenden", isOn: $usePersonal)
                    .disabled(!model.personalLipModelAvailable)
                    .onChange(of: usePersonal) { _, _ in Task { await model.reloadPersonalLipModel() } }
                if let r = LipTrainer.activeReport() {
                    Text(r).font(.footnote).foregroundStyle(.secondary)
                    Button("Persönliches Modell löschen", role: .destructive) {
                        try? FileManager.default.removeItem(at: AppModel.personalLipDir)
                        Task { await model.reloadPersonalLipModel() }
                    }
                } else {
                    Text("Noch kein persönliches Modell.").font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("3. Persönliches Modell") }
        }
        .formStyle(.grouped)
        .navigationTitle("Auf meine Lippen anpassen")
        .onDisappear { stopRecording() }
    }

    // MARK: Aufnehmen

    private func startRecording() {
        message = ""; sessionCount = 0
        recording = true
        task = Task { await record() }
    }

    private func stopRecording() {
        task?.cancel()
        silent.listener.cancel()
        recording = false
    }

    private func record() async {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let folder = LipTrainer.trainRoot.appendingPathComponent(stamp, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let listener = silent.listener
        listener.recordsMouth = true
        listener.allowsLongPauses = true
        defer { model.configureLipServer(); recording = false; phase = "" }
        var rows: [LipEvalView.Row] = []
        var queue = LipTrainer.nextSentences()
        while !Task.isCancelled, !queue.isEmpty {
            sentence = queue[0]
            do {
                let cap = try await listener.capture(onState: { s in
                    phase = switch s {
                    case .starting: "Kamera startet …"
                    case .calibrating: "Mund kurz still halten …"
                    case .waiting: "Jetzt lautlos sprechen"
                    case .speaking: "Ich sehe zu …"
                    }
                }, onLevel: { l in level = l })
                let index = rows.count
                for a in MouthAlignment.allCases {
                    guard let clip = cap.mouth(a), clip.count >= 10 else { continue }
                    try? clip.resampled(to: 25).gray.write(to: folder.appendingPathComponent(String(format: "%02d-%@.gray", index, a.rawValue)))
                }
                rows.append(LipEvalView.Row(index: index, reference: sentence))
                if let data = try? JSONEncoder().encode(rows) { try? data.write(to: folder.appendingPathComponent("results.json")) }
                queue.removeFirst()
                sessionCount += 1
                recorded += 1
                if index >= 98 { break } // höchstens 99 Sätze pro Ordner (zweistellige Dateinamen)
            } catch is CancellationError {
                guard skipping, !Task.isCancelled else { break }
                skipping = false
                queue.removeFirst()
            } catch {
                message = error.localizedDescription
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
        if rows.isEmpty { try? FileManager.default.removeItem(at: folder) }
        message = "\(sessionCount) Sätze in dieser Runde aufgenommen."
    }
}

/// Führt das Training aus (läuft weiter, auch wenn die Ansicht geschlossen wird).
@Observable
@MainActor
final class LipTrainer {
    static let shared = LipTrainer()
    private(set) var running = false
    private(set) var status = ""
    @ObservationIgnored private var process: Process?

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OSKAR", isDirectory: true)
    }
    static var trainRoot: URL { root.appendingPathComponent("LipTrain", isDirectory: true) }

    /// Alle bisher aufgenommenen Trainingssätze.
    static func recordedSentences() -> [String] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: trainRoot, includingPropertiesForKeys: nil)) ?? []
        return dirs.flatMap { d -> [String] in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("results.json")),
                  let rows = try? JSONDecoder().decode([LipEvalView.Row].self, from: data) else { return [] }
            return rows.map(\.reference)
        }
    }
    static func recordedCount() -> Int { recordedSentences().count }

    /// Zuerst noch nicht aufgenommene Sätze, danach Wiederholungen (zweite Aufnahmen helfen ebenfalls).
    static func nextSentences() -> [String] {
        let done = Dictionary(recordedSentences().map { ($0, 1) }, uniquingKeysWith: +)
        return LipTrainSentences.all.shuffled().sorted { done[$0, default: 0] < done[$1, default: 0] }
    }

    static func activeReport() -> String? {
        let url = AppModel.personalLipDir.appendingPathComponent("report.json")
        guard let data = try? Data(contentsOf: url),
              let r = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let n = r["recordings"] as? Int ?? 0
        let date = (r["date"] as? String ?? "").prefix(16).replacingOccurrences(of: "T", with: " ")
        if let b = r["werBefore"] as? Double, let a = r["werAfter"] as? Double {
            return String(format: "Trainiert am %@ mit %d Sätzen · unbekannte Sätze: %.0f %% → %.0f %% Wortfehler", String(date), n, b * 100, a * 100)
        }
        return "Trainiert am \(date) mit \(n) Sätzen"
    }

    /// Projektordner mit Tools/avsr/personalize.py und der Python-Umgebung (einmal wählen).
    private func projectFolder() -> URL? {
        func valid(_ u: URL) -> Bool {
            FileManager.default.fileExists(atPath: u.appendingPathComponent("Tools/avsr/personalize.py").path)
                && FileManager.default.isExecutableFile(atPath: u.appendingPathComponent("Vendor/MultiVSR/.venv/bin/python").path)
        }
        if !Prefs.lipToolsPath.isEmpty, valid(URL(fileURLWithPath: Prefs.lipToolsPath)) { return URL(fileURLWithPath: Prefs.lipToolsPath) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "OSKAR-Projektordner wählen (enthält Tools/avsr und Vendor/MultiVSR/.venv)"
        guard panel.runModal() == .OK, let u = panel.url else { return nil }
        guard valid(u) else { status = "In diesem Ordner fehlen Tools/avsr/personalize.py oder Vendor/MultiVSR/.venv."; return nil }
        Prefs.lipToolsPath = u.path
        return u
    }

    func start(model: AppModel) {
        guard !running, let project = projectFolder() else { return }
        running = true
        status = "Starte …"
        let p = Process()
        p.executableURL = project.appendingPathComponent("Vendor/MultiVSR/.venv/bin/python")
        p.arguments = [project.appendingPathComponent("Tools/avsr/personalize.py").path, "--data", Self.root.path]
        p.currentDirectoryURL = project
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        process = p
        Task {
            do { try p.run() } catch { status = "Konnte das Training nicht starten: \(error.localizedDescription)"; running = false; return }
            var lastLines: [String] = []
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    if line.hasPrefix("FORTSCHRITT: ") { status = String(line.dropFirst(13)) }
                    lastLines.append(line); if lastLines.count > 5 { lastLines.removeFirst() }
                }
            } catch {}
            p.waitUntilExit()
            process = nil
            if p.terminationReason == .uncaughtSignal { status = "Abgebrochen."; running = false; return }
            guard p.terminationStatus == 0 else {
                if !status.hasPrefix("Zu wenig") { status += "\n" + lastLines.joined(separator: "\n") }
                running = false; return
            }
            await adopt(model: model)
            running = false
        }
    }

    func cancel() { process?.terminate() }

    /// Neues Modell kompilieren und übernehmen – nur wenn es unbekannte Sätze besser liest als das Original.
    private func adopt(model: AppModel) async {
        let fm = FileManager.default
        let new = Self.root.appendingPathComponent("PersonalLipModel/new", isDirectory: true)
        defer { try? fm.removeItem(at: new) }
        guard let data = try? Data(contentsOf: new.appendingPathComponent("report.json")),
              let r = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { status = "Kein Ergebnis gefunden."; return }
        let done = status
        if let b = r["werBefore"] as? Double, let a = r["werAfter"] as? Double, a >= b {
            status = done + " Nicht besser als das Original – nicht übernommen."
            return
        }
        status = "Bereite das Modell vor …"
        let staging = Self.root.appendingPathComponent("PersonalLipModel/staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            for name in ["AVSREncoder", "AVSRDecoder"] {
                let compiled = try await MLModel.compileModel(at: new.appendingPathComponent("\(name).mlpackage"))
                try fm.moveItem(at: compiled, to: staging.appendingPathComponent("\(name).mlmodelc"))
            }
            try fm.copyItem(at: new.appendingPathComponent("avsr_vocab.txt"), to: staging.appendingPathComponent("avsr_vocab.txt"))
            try fm.copyItem(at: new.appendingPathComponent("report.json"), to: staging.appendingPathComponent("report.json"))
            try? fm.removeItem(at: AppModel.personalLipDir)
            try fm.moveItem(at: staging, to: AppModel.personalLipDir)
        } catch {
            status = "Übernehmen fehlgeschlagen: \(error.localizedDescription)"; return
        }
        Prefs.usePersonalLip = true
        await model.reloadPersonalLipModel()
        status = done + " Übernommen."
    }
}

/// Trainingssätze: Befehle an OSKAR und Alltagssprache – bewusst ohne die 20 Sätze der Messung.
enum LipTrainSentences {
    static let all = [
        // Befehle
        "Turn on the lights", "Turn off the lights in the kitchen", "Set a timer for ten minutes", "Cancel the timer",
        "Wake me up at six tomorrow", "Snooze the alarm", "Turn off all alarms", "What is the date today",
        "What day is it tomorrow", "Will it rain this afternoon", "How cold is it outside", "Do I need an umbrella",
        "Play my favourite playlist", "Skip this song", "Go back to the last song", "Play the next episode",
        "Turn it up a little", "Make it quieter", "Mute the sound", "Resume the music",
        "Call my brother", "Call my father on his mobile", "Text my sister that I am on my way",
        "Reply that I will be late", "Read the last message", "Who called me today", "Send an email to my boss",
        "Add eggs to my shopping list", "What is on my shopping list", "Remind me to call the doctor",
        "Remind me tomorrow at noon", "Create a new note", "Add a meeting on Friday at ten",
        "Move my appointment to Monday", "When is my next meeting", "Cancel my last appointment",
        "Open the browser", "Search for pizza near me", "Show me the news", "Read me the headlines",
        "Translate this into German", "How do you say thank you in French", "Take a screenshot",
        "Close this window", "Open my photos", "Start a video call", "Lock the screen", "Go to sleep",
        "Stop listening", "Start again", "Yes please", "No thank you", "That is correct", "That is wrong",
        "Repeat that please", "Say it again slowly", "Help me", "Never mind", "Okay go ahead", "Wait a moment",
        // Alltag
        "I am going for a walk", "I will be home in twenty minutes", "Let us have dinner at eight",
        "Can you pick me up later", "I left my keys at home", "The train is delayed again",
        "I need to buy new shoes", "My phone battery is almost empty", "It is a beautiful day today",
        "I am really tired tonight", "Could you open the window", "Please close the door behind you",
        "I would like some water", "Do you want to watch a movie", "The film starts in ten minutes",
        "I have a headache", "I am feeling much better now", "Let me think about it",
        "That sounds like a great idea", "I do not agree with you", "We should leave soon",
        "How was your weekend", "I went to the beach with my friends", "The children are playing outside",
        "Dinner is ready", "Please wash your hands", "Where did you put my glasses", "I cannot find my wallet",
        "The weather is getting warmer", "It might snow tonight", "My birthday is next week",
        "Happy birthday to you", "Congratulations on your new job", "I miss you very much",
        "See you tomorrow morning", "Have a safe trip", "Drive carefully", "Good night and sleep well",
        "What are you doing this evening", "I am working from home today", "The meeting went very well",
        "Can we talk later", "I am sorry for being late", "No problem at all", "That is very kind of you",
        "I will think about it", "Let me check my calendar", "Send me the address please",
        "How much does it cost", "That is too expensive", "I will pay by card", "Keep the change",
        "One coffee with milk please", "A glass of red wine please", "Can I have the bill",
        "The food was delicious", "I am allergic to nuts", "Is there a table for two",
        "Where is the train station", "Turn left at the corner", "Go straight ahead", "It is just around the corner",
        "How far is the airport", "When does the shop close", "The museum opens at ten",
        "Do you speak English", "I do not understand", "Could you speak more slowly", "What does that mean",
        "I need to see a doctor", "Please call an ambulance", "Is everything all right",
        "The sun is shining", "Look at the beautiful sunset", "The garden needs water",
        "Feed the cat please", "Take the dog for a walk", "The baby is sleeping", "Be quiet please",
        "I love this song", "Turn the music off", "This book is really interesting", "I read the news this morning",
        "The game starts at seven", "Our team won the match", "Let us go to the park", "I want to learn to cook",
        "The kitchen is very clean", "Please do the dishes", "Put the milk in the fridge", "The bread is fresh",
        "I forgot my password", "The internet is very slow", "Charge my phone please", "Restart the computer",
    ]
}
#endif
