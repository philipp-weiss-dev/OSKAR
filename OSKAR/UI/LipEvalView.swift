import SwiftUI
import SilentSpeechKit

/// Misst, wie genau OSKAR englisch von den Lippen liest: feste Testsätze lautlos sprechen, jede Aufnahme mit allen
/// Ausrichtungen lesen, Wortfehlerrate (WER) vergleichen. Die Aufnahmen landen als Mundbilder im Ordner „LipEval“,
/// damit `Tools/avsr/evaluate.py` sie später mit anderen Modellen auswerten kann.
struct LipEvalView: View {
    @Environment(AppModel.self) private var model

    static let sentences = [
        "What's the weather like tomorrow", "Set an alarm for seven thirty", "Play some music",
        "Call my mother", "Send a message to Anna", "Turn the volume down", "What time is it",
        "Remind me to buy milk", "How are you today", "Open my calendar", "I would like a cup of coffee",
        "The meeting starts at nine", "Thank you very much", "Read my new messages", "Stop the music",
        "What is on my schedule today", "Good morning", "Tell me a joke", "Pause the podcast",
        "Where is the nearest pharmacy",
    ]

    struct Row: Identifiable, Codable {
        var index: Int
        var reference: String
        var hypotheses: [String: String] = [:]
        var seconds: [String: Double] = [:]
        var id: Int { index }
    }

    @State private var rows: [Row] = []
    @State private var current = 0
    @State private var running = false
    @State private var phase = ""
    @State private var folder: URL?
    @State private var message = ""
    @State private var task: Task<Void, Never>?
    @State private var level: Float = 0
    @State private var skipping = false

    private var silent: SilentSpeech { model.silent }
    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        Form {
            Section {
                if running {
                    VStack(spacing: 10) {
                        CameraPreview(session: silent.listener.session)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Text("Satz \(current + 1) von \(Self.sentences.count) – lautlos sprechen:")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(Self.sentences[min(current, Self.sentences.count - 1)])
                            .font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                        Text(phase).font(.callout)
                        ProgressView(value: Double(level)).tint(glow)
                        HStack {
                            Button("Überspringen") { skip() }
                            Spacer()
                            Button("Beenden", role: .cancel) { stop() }
                        }
                    }
                    .padding(.vertical, 6)
                } else {
                    Button { start() } label: {
                        Label(rows.isEmpty ? "Messung starten" : "Neue Messung starten", systemImage: "play.circle")
                    }
                }
                if !message.isEmpty { Text(message).font(.footnote) }
            } footer: {
                Text("Schau frontal in die Kamera, halte kurz den Mund still, sprich den angezeigten Satz lautlos in normalem Tempo und halt danach still. OSKAR liest jede Aufnahme mit allen Ausrichtungen und übernimmt am Ende die genaueste. Etwa 5 Minuten.")
            }

            if !rows.isEmpty {
                Section("Wortfehlerrate (niedriger = besser)") {
                    ForEach(summary, id: \.alignment) { s in
                        HStack {
                            Text(s.alignment.label)
                            if s.alignment == Prefs.lipAlignment { Image(systemName: "checkmark.circle.fill").foregroundStyle(glow) }
                            Spacer()
                            Text(String(format: "%.0f %%", s.wer * 100)).monospacedDigit().bold()
                            Text(String(format: "· %.1f s", s.seconds)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Sätze") {
                    ForEach(rows.reversed()) { r in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.reference).bold()
                            ForEach(MouthAlignment.allCases, id: \.self) { a in
                                if let h = r.hypotheses[a.rawValue] {
                                    Text("\(a.label): \(h.isEmpty ? "–" : h)  (\(Self.errors(r.reference, h)) Fehler)")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if let folder {
                    Section {
                        Text(folder.path).font(.caption).textSelection(.enabled)
                        #if os(macOS)
                        Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        #endif
                    } header: { Text("Aufnahmen") }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Genauigkeit messen")
        .onDisappear { stop() }
    }

    // MARK: Ablauf

    private func start() {
        rows = []; current = 0; message = ""
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR/LipEval/\(stamp)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        folder = base
        running = true
        task = Task { await run() }
    }

    private func run() async {
        phase = "Lade Lippenlese-Modell …"
        guard let reader = await model.loadFreeLipReader() else {
            message = "Das englische Lippenlese-Modell fehlt in dieser App-Version."
            running = false; return
        }
        let listener = silent.listener
        listener.recordsMouth = true
        listener.allowsLongPauses = true
        defer { model.configureLipServer(); running = false; phase = "" }
        while current < Self.sentences.count, !Task.isCancelled {
            let sentence = Self.sentences[current]
            do {
                phase = "Mund kurz still halten …"
                let cap = try await listener.capture(onState: { s in
                    phase = switch s {
                    case .starting: "Kamera startet …"
                    case .calibrating: "Mund kurz still halten …"
                    case .waiting: "Jetzt lautlos sprechen"
                    case .speaking: "Ich sehe zu …"
                    }
                }, onLevel: { l in level = l })
                phase = "Werte aus …"
                var row = Row(index: current, reference: sentence)
                for a in MouthAlignment.allCases {
                    guard let clip = cap.mouth(a), clip.count >= 10 else { continue }
                    let t = Date()
                    let text = (try? await reader.read(clip)) ?? ""
                    row.hypotheses[a.rawValue] = text
                    row.seconds[a.rawValue] = Date().timeIntervalSince(t)
                    save(clip.resampled(to: 25), name: String(format: "%02d-%@.gray", current, a.rawValue))
                }
                rows.append(row)
                saveResults()
                current += 1
            } catch is CancellationError {
                guard skipping, !Task.isCancelled else { break }
                skipping = false
                current += 1
            } catch {
                message = error.localizedDescription
                try? await Task.sleep(for: .seconds(1.5)) // z. B. kein Gesicht → derselbe Satz noch einmal
            }
        }
        if current >= Self.sentences.count { adoptBest() }
    }

    private func skip() {
        skipping = true
        silent.listener.cancel()
    }

    private func stop() {
        task?.cancel()
        silent.listener.cancel()
        if !rows.isEmpty, running { adoptBest() }
        running = false
    }

    /// Beste Ausrichtung fürs freie Lesen übernehmen.
    private func adoptBest() {
        guard let best = summary.first, rows.count >= 5 else { return }
        Prefs.lipAlignment = best.alignment
        model.configureLipServer()
        message = "Übernommen: \(best.alignment.label) (\(String(format: "%.0f", best.wer * 100)) % Wortfehler bei \(rows.count) Sätzen)."
    }

    // MARK: Auswertung

    struct Summary { let alignment: MouthAlignment; let wer: Double; let seconds: Double }

    private var summary: [Summary] {
        MouthAlignment.allCases.compactMap { a in
            var err = 0, total = 0, sec = 0.0, n = 0
            for r in rows {
                guard let h = r.hypotheses[a.rawValue] else { continue }
                err += Self.errors(r.reference, h); total += Self.words(r.reference).count
                sec += r.seconds[a.rawValue] ?? 0; n += 1
            }
            return total > 0 ? Summary(alignment: a, wer: Double(err) / Double(total), seconds: sec / Double(max(1, n))) : nil
        }
        .sorted { $0.wer < $1.wer }
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    /// Wortfehler (Ersetzen, Auslassen, Einfügen) – Levenshtein über Wörter.
    static func errors(_ reference: String, _ hypothesis: String) -> Int {
        let a = words(reference), b = words(hypothesis)
        var d = Array(0...b.count)
        for i in 1...max(1, a.count) where !a.isEmpty {
            var prev = d[0]; d[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let cur = d[j]
                d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return a.isEmpty ? b.count : d[b.count]
    }

    private func save(_ clip: MouthClip, name: String) {
        guard let folder else { return }
        try? clip.gray.write(to: folder.appendingPathComponent(name))
    }

    private func saveResults() {
        guard let folder, let data = try? JSONEncoder().encode(rows) else { return }
        try? data.write(to: folder.appendingPathComponent("results.json"))
    }
}
