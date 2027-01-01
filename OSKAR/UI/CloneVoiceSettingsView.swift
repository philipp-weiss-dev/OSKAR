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
    @State private var steps = Prefs.cloneVoiceSteps
    @State private var consent = false
    @State private var recorder: AVAudioRecorder?
    @State private var recordStart: Date?
    @State private var recorded: URL?
    @State private var importing = false
    @State private var addingTo: CloneVoice?
    /// Eigenes Sprachbeispiel für (Stimme, Sprache) wird gerade ausgewählt.
    @State private var accentTarget: (voice: CloneVoice, lang: String)?
    @State private var importingAccent = false
    @State private var addRecording: CloneVoice?
    @State private var error: String?
    @State private var tick = Date()
    @State private var showScript = false
    /// Wie weit im Beispieltext vorgelesen wurde (Zeichen) – wächst, solange ins Mikrofon gesprochen wird.
    @State private var readPosition: Double = 0
    /// Spracherkennung, die beim Vorlesen die Stelle im Beispieltext findet.
    @State private var readAlong = ReadAlong(text: Self.script.map(\.text).joined(separator: " "))
    /// Wann (Sekunden in der laufenden Aufnahme) welcher Absatz des Beispieltexts dran war; -1 = Popup zu, frei gesprochen.
    @State private var moodLog: [(time: Double, part: Int)] = []
    /// Stimmungs-Abschnitte der letzten Aufnahme, bis daraus eine Stimme angelegt wird.
    @State private var recordedMoods: [CloneVoice.MoodMark] = []
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    /// Aussprache je Sprache: vorhandene Sprachen (antippen zum Entfernen) und „Sprache +“ – automatisch oder eigenes Beispiel.
    private func accentRow(_ v: CloneVoice) -> some View {
        let _ = tick
        let list = v.accents
        return HStack(spacing: 6) {
            Text("Aussprache:").font(.caption).foregroundStyle(.secondary)
            ForEach(list) { a in
                Menu {
                    Button("Entfernen", role: .destructive) { v.removeAccent(a.lang); tick = Date() }
                } label: {
                    Text("\(NativeAccent.label(a.lang)) · \(a.own ? "eigenes Beispiel" : "auto")").font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Menu {
                ForEach(NativeAccent.languages.filter { l in !list.contains { $0.lang == l.code } }, id: \.code) { l in
                    Menu(l.label) {
                        Button("Automatisch") {
                            try? v.addAccent(l.code); tick = Date()
                            Task { _ = await NativeAccent.reference(l.code); tick = Date() }
                        }
                        Button("Eigenes Sprachbeispiel hochladen …") { accentTarget = (v, l.code); importingAccent = true }
                    }
                }
            } label: {
                Text(list.isEmpty ? "Sprache +" : "+").font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Aussprache und Satzmelodie einer Sprache von einer muttersprachlichen Vorlage, der Klang bleibt diese Stimme. Automatisch: Thorsten bzw. die beste Apple-Stimme liest vor. Eigenes Beispiel: 10–30 s klare Aufnahme einer Person, die die Sprache als Muttersprache spricht (nur mit Einverständnis).")
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Stimm-Server", value: CloneVoiceServer.isInstalled ? server.phaseText : "nicht installiert")
                Picker("Klang", selection: $steps) {
                    Text("Schnell").tag(4)
                    Text("Ausgewogen").tag(6)
                    Text("Fein (langsamer)").tag(10)
                }
                .onChange(of: steps) { _, s in Prefs.cloneVoiceSteps = s; server.qualityChanged() }
                if !CloneVoiceServer.isInstalled {
                    Text("Einmalig im Terminal: sh Tools/voice/setup.sh (lädt mlx-audio und das Stimm-Modell Chatterbox V3, ca. 3 GB).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Die Stimme wird lokal auf diesem Mac erzeugt (Chatterbox, Open Source). Aufnahmen und Texte verlassen den Mac nicht. Bis der Server bereit ist, spricht OSKAR mit der normalen Stimme. OSKAR fängt erst an zu sprechen, wenn genug vorausberechnet ist – dann gibt es keine Lücken mitten in der Antwort. „Schnell“ verkürzt die Wartezeit am Anfang, „Fein“ trifft die Stimme am besten, rechnet aber etwa doppelt so lange.")
            }

            Section("Meine Stimmen") {
                if voices.isEmpty { Text("Noch keine eigene Stimme.").foregroundStyle(.secondary) }
                ForEach(voices) { v in
                    HStack {
                        Image(systemName: selected == v.tag ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected == v.tag ? Color.accentColor : .secondary)
                        VStack(alignment: .leading) {
                            Text(v.name)
                            Text("\(Self.duration(v.seconds)) Material\(Self.moodSummary(v)) · Einverständnis bestätigt am \(v.consentAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                            accentRow(v)
                            LaughterRow(voice: v)
                        }
                        Spacer()
                        Menu("Material +") {
                            Button("Aufnahme anhängen") { addRecording = v; startRecording() }
                            Button("Datei anhängen …") { addingTo = v; importing = true }
                        }
                        .fixedSize()
                        .disabled(recordStart != nil || v.seconds >= Double(CloneVoice.maxSeconds) - 1)
                        Button("Original") { NSSound(contentsOf: v.file, byReference: true)?.play() }
                        Button("Verwenden") { selected = v.tag }.disabled(selected == v.tag)
                        Button(role: .destructive) {
                            if selected == v.tag { selected = "" }
                            CloneVoice.remove(v); voices = CloneVoice.all()
                        } label: { Image(systemName: "trash") }
                    }
                }
            }

            .fileImporter(isPresented: $importingAccent, allowedContentTypes: [.audio]) { result in
                guard case .success(let url) = result, let t = accentTarget else { accentTarget = nil; return }
                accentTarget = nil
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do { try t.voice.addAccent(t.lang, sample: url) } catch { self.error = error.localizedDescription }
                tick = Date()
            }
            Section {
                TextField("Name der Stimme", text: $name)
                HStack {
                    if let start = recordStart {
                        Button { stopRecording() } label: { Label("Stopp", systemImage: "stop.circle.fill") }
                            .tint(.red)
                        Text(Self.duration(tick.timeIntervalSince(start))).monospacedDigit()
                        if let v = addRecording { Text("– wird an „\(v.name)“ angehängt").foregroundStyle(.secondary) }
                        else if tick.timeIntervalSince(start) < 10 { Text("– mindestens 10 s").foregroundStyle(.secondary) }
                    } else {
                        Button { startRecording() } label: { Label(recorded == nil ? "Aufnehmen" : "Neu aufnehmen", systemImage: "mic.circle") }
                        Button("Datei wählen …") { importing = true }
                        if let recorded {
                            Button("Anhören") { NSSound(contentsOf: recorded, byReference: true)?.play() }
                        }
                    }
                    Spacer()
                    Button { showScript.toggle() } label: { Image(systemName: "questionmark.circle") }
                        .buttonStyle(.borderless)
                        .help("Beispieltext zum Vorlesen – mit Stimmungen, läuft beim Sprechen mit")
                        .popover(isPresented: $showScript, arrowEdge: .trailing) { scriptPopover }
                }
                Toggle("Das ist meine eigene Stimme, oder die Person hat mir erlaubt, ihre Stimme so zu verwenden.", isOn: $consent)
                Button("Stimme anlegen") { create() }
                    .disabled(!consent || recorded == nil || recordStart != nil)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } header: { Text("Neue Stimme") } footer: {
                Text("Sprich in ruhiger Umgebung natürlich, was du willst (mindestens 10 Sekunden) – oder wähle eine saubere Aufnahme ohne Musik und mit nur einer Person. Einen Beispieltext mit verschiedenen Stimmungen gibt es über das Fragezeichen. Mehr Material (bis 5 Minuten, verschiedene Stimmungen) macht den Klang stabiler und ähnlicher: über „Material +“ jederzeit anhängen. Stimmen anderer nur mit deren Einverständnis, keine Promis.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Eigene Stimmen")
        .onReceive(timer) { now in
            tick = now
            // Beispieltext mitlaufen lassen, solange gesprochen wird (Pausen halten ihn an)
            // Nur bei offenem Popup – frei Gesprochenes bekommt keine Stimmung.
            if let r = recorder, recordStart != nil {
                if showScript {
                    r.updateMeters()
                    // Die Stelle bestimmt allein die Spracherkennung (ReadAlong) – keine Schätzung nach Lautstärke mehr,
                    // die lief voraus und sprang
                }
                // Merken, wann welcher Stimmungs-Absatz gelesen wurde
                let part = showScript ? Self.script[currentSentence].part : -1
                if moodLog.last?.part != part { moodLog.append((r.currentTime, part)) }
            }
            if let start = recordStart, now.timeIntervalSince(start) >= Double(CloneVoice.maxSeconds) { stopRecording() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result, let v = addingTo {
                addingTo = nil
                appendMaterial(v, url)
            } else if case .success(let url) = result {
                recorded = url; recordedMoods = []
                if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
            }
        }
        .onDisappear { recorder?.stop(); readAlong.stop() }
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
                    r.isMeteringEnabled = true
                    // Neue Stimme: Beispieltext von vorn; beim Anhängen dort weiterlesen, wo man war
                    if addRecording == nil { readPosition = 0 }
                    moodLog = []
                    guard r.record() else { error = "Aufnahme ließ sich nicht starten."; return }
                    recorder = r; recordStart = Date(); if addRecording == nil { recorded = nil }
                    readAlong.jump(to: readPosition)
                    readAlong.onMove = { pos in readPosition = pos }
                    readAlong.start()
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func stopRecording() {
        guard let r = recorder else { return }
        let moods = Self.moodMarks(moodLog, until: r.currentTime)
        r.stop()
        readAlong.stop()
        recorder = nil; recordStart = nil; moodLog = []
        if let v = addRecording { addRecording = nil; appendMaterial(v, r.url, moods: moods) }
        else { recorded = r.url; recordedMoods = moods }
    }

    /// Mitschrift der Absätze → Stimmungs-Abschnitte (Absätze ohne passende OSKAR-Emotion und Freies fallen weg).
    private static func moodMarks(_ log: [(time: Double, part: Int)], until end: Double) -> [CloneVoice.MoodMark] {
        log.enumerated().compactMap { i, entry in
            guard entry.part >= 0, let e = CloneVoice.readingParts[entry.part].emotion else { return nil }
            let stop = i + 1 < log.count ? log[i + 1].time : end
            return stop - entry.time >= 2 ? CloneVoice.MoodMark(start: entry.time, end: stop, emotion: e.rawValue) : nil
        }
    }

    private func appendMaterial(_ v: CloneVoice, _ url: URL, moods: [CloneVoice.MoodMark] = []) {
        do {
            try CloneVoice.append(v, from: url, moods: moods)
            voices = CloneVoice.all(); error = nil
            // Server rechnet die Stimme beim nächsten Satz neu (Datei hat sich geändert)
        } catch { self.error = error.localizedDescription }
    }

    /// „ · 6 Stimmungen“, wenn Stimmungs-Abschnitte gemerkt sind.
    private static func moodSummary(_ v: CloneVoice) -> String {
        let n = Set(v.moods.map(\.emotion)).subtracting(["neutral"]).count
        return n == 0 ? "" : " · \(n) Stimmung\(n == 1 ? "" : "en")"
    }

    // MARK: - Beispieltext (Popup)

    /// Satz des Beispieltexts mit Absatz und Startposition (Zeichen) – für den Mitlauf.
    private struct ScriptSentence { let part: Int; let text: String; let start: Int }
    private static let script: [ScriptSentence] = {
        var out: [ScriptSentence] = [], pos = 0
        for (p, part) in CloneVoice.readingParts.enumerated() {
            for s in part.sentences { out.append(ScriptSentence(part: p, text: s, start: pos)); pos += s.count + 1 }
        }
        return out
    }()
    private static let scriptLength = script.last.map { $0.start + $0.text.count } ?? 0
    /// Gemütliches Vorlesetempo, gezählt nur während gesprochen wird.
    private static let charsPerSecond = 14.0

    private var currentSentence: Int {
        Self.script.lastIndex { Double($0.start) <= readPosition } ?? 0
    }

    private var scriptPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Beispieltext", systemImage: "text.quote").font(.headline)
                Text("nur ein Vorschlag").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let start = recordStart {
                    Text(Self.duration(tick.timeIntervalSince(start))).monospacedDigit().foregroundStyle(.secondary)
                    Button { stopRecording() } label: { Label("Stopp", systemImage: "stop.circle.fill") }.tint(.red)
                } else {
                    Button { startRecording() } label: { Label("Aufnehmen", systemImage: "mic.circle") }
                }
            }
            Text("Jeder Absatz hat eine Stimmung – sprich sie hörbar, gern etwas übertrieben. Solange dieses Fenster offen ist, merkt sich OSKAR, welche Stelle der Aufnahme welche Stimmung hat, und spricht später traurige, fröhliche oder ruhige Antworten aus genau diesen Stellen. Der Text läuft mit, während du sprichst; hängt er hinterher oder ist er voraus, klick auf den Satz, bei dem du bist.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(CloneVoice.readingParts.enumerated()), id: \.offset) { p, part in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(part.mood).font(.caption.weight(.semibold))
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(Self.moodColor(part.mood).opacity(0.2), in: Capsule())
                                        .foregroundStyle(Self.moodColor(part.mood))
                                    Text(part.hint).font(.caption).foregroundStyle(.secondary)
                                }
                                ForEach(Self.script.indices.filter { Self.script[$0].part == p }, id: \.self) { i in
                                    let current = recordStart != nil || readPosition > 0 ? i == currentSentence : false
                                    Text(Self.script[i].text)
                                        .font(.title3)
                                        .foregroundStyle(i < currentSentence ? .secondary : .primary)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(current ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .contentShape(Rectangle())
                                        .onTapGesture { readPosition = Double(Self.script[i].start); readAlong.jump(to: readPosition) }
                                        .id("satz-\(i)")
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                // Sanft mitscrollen: aktueller Satz im oberen Drittel, damit das Folgende sichtbar bleibt –
                // ohne harte Sprünge in die Mitte
                .onChange(of: currentSentence) { _, i in
                    withAnimation(.easeInOut(duration: 0.9)) { proxy.scrollTo("satz-\(i)", anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
                .onAppear { proxy.scrollTo("satz-\(currentSentence)", anchor: UnitPoint(x: 0.5, y: 0.3)) }
            }
        }
        .padding(14)
        .frame(width: 500, height: 460)
    }

    private static func moodColor(_ mood: String) -> Color {
        switch mood {
        case "überrascht": .orange
        case "ruhig", "erzählend": .teal
        case "verträumt": .indigo
        case "begeistert": .pink
        case "neugierig": .purple
        case "fröhlich": .yellow
        case "besorgt": .brown
        case "traurig": .blue
        case "genervt": .red
        case "herzlich": .mint
        default: .gray
        }
    }

    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 60 ? String(format: "%d:%02d min", t / 60, t % 60) : "\(t) s"
    }

    private func create() {
        guard let source = recorded else { return }
        do {
            let v = try CloneVoice.add(name: name, from: source, moods: recordedMoods)
            voices = CloneVoice.all()
            selected = v.tag
            name = ""; consent = false; recorded = nil; recordedMoods = []; error = nil
        } catch { self.error = error.localizedDescription }
    }
}
#endif

#if os(macOS)
/// Lach-Clips einer eigenen Stimme: erzeugen (lädt einmalig Chatterbox Turbo – erst nach Bestätigung), anhören, löschen.
struct LaughterRow: View {
    let voice: CloneVoice
    @State private var clips: [URL] = []
    @State private var busy: String?
    @State private var askSize: Int64?
    @State private var error: String?

    var body: some View {
        HStack(spacing: 6) {
            Text("Lachen:").font(.caption).foregroundStyle(.secondary)
            if let busy {
                ProgressView().controlSize(.mini)
                Text(busy).font(.caption).foregroundStyle(.secondary)
            } else if clips.isEmpty {
                Button("Lach-Clips erzeugen …") { checkSize() }.font(.caption).buttonStyle(.borderless)
            } else {
                ForEach(clips, id: \.self) { url in
                    Menu {
                        Button("Anhören") { NSSound(contentsOf: url, byReference: true)?.play() }
                        Button("Löschen", role: .destructive) { Laughter.remove(url); reload() }
                    } label: {
                        Text(url.lastPathComponent.hasPrefix("chuckle") ? "😏" : "😄").font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                Button("Alle löschen", role: .destructive) { Laughter.removeAll(for: voice); reload() }
                    .font(.caption).buttonStyle(.borderless)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2) }
        }
        .onAppear(perform: reload)
        .alert("Lach-Clips erzeugen?", isPresented: Binding(get: { askSize != nil }, set: { if !$0 { askSize = nil } })) {
            Button("Laden, erzeugen, Modell danach löschen") { generate(keep: false) }
            Button("Laden, erzeugen, Modell behalten") { generate(keep: true) }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            let size = askSize ?? 0
            Text(size == 0
                 ? "Chatterbox Turbo ist schon vorhanden. OSKAR erzeugt damit aus „\(voice.name)“ sechs kurze Lacher (läuft lokal, etwa eine Minute)."
                 : "Dafür lädt OSKAR einmalig Chatterbox Turbo (ResembleAI/chatterbox-turbo, \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))) von Hugging Face und erzeugt daraus mit „\(voice.name)“ sechs kurze Lacher. Alles lokal. Danach kannst du das Modell wieder löschen – die Lacher bleiben. Einzelne Lacher, die nicht passen, kannst du anhören und löschen.")
        }
    }

    private func reload() { clips = Laughter.clips(for: voice) }

    private func checkSize() {
        error = nil
        busy = "Prüfe Größe …"
        Task {
            do { askSize = try await Laughter.downloadSize() } catch { self.error = error.localizedDescription }
            busy = nil
        }
    }

    private func generate(keep: Bool) {
        busy = "Lädt und erzeugt … (kann einige Minuten dauern)"
        Task {
            do { _ = try await Laughter.generate(for: voice, removeModelAfter: !keep) } catch { self.error = error.localizedDescription }
            busy = nil
            reload()
        }
    }
}
#endif

