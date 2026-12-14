import AVFoundation
import SwiftUI

/// Mitschauen starten (Profil, Quelle, Ziel) bzw. laufende Sitzung verfolgen.
struct CopilotView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var session = CopilotSession.shared
    @State private var profileID = CopilotProfile.homework.id
    @State private var goal = ""
    @State private var source: CopilotSourceChoice?
    @State private var cameras: [AVCaptureDevice] = []
    @State private var windows: [(id: UInt32, title: String)] = []
    @State private var handsFree = true
    @State private var level = CopilotChattiness.saved(for: .homework)
    @State private var interval: Double = CopilotProfile.homework.manualInterval ?? CopilotProfile.homework.defaultInterval(CopilotChattiness.saved(for: .homework))
    @State private var intervalManual = CopilotProfile.homework.manualInterval != nil
    @State private var error: String?
    @State private var starting = false
    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        NavigationStack {
            Form {
                if session.active { running } else { setup }
            }
            .formStyle(.grouped)
            .navigationTitle("Mitschauen")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            #endif
        }
        .macSheetBar("Mitschauen") { dismiss() }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 600)
        #endif
        .task { await loadSources() }
        .onChange(of: profileID) { _, id in
            if let saved = CopilotSourceChoice.saved(for: id) { source = saved }
            level = CopilotChattiness.saved(for: CopilotProfile.byID(id))
            loadInterval()
        }
        .onChange(of: level) { _, _ in if !intervalManual { loadInterval() } }
    }

    // MARK: Einrichten

    @ViewBuilder private var setup: some View {
        Section {
            Picker("Aufgabe", selection: $profileID) {
                ForEach(CopilotProfile.all) { p in Label(p.title, systemImage: p.symbol).tag(p.id) }
            }
            TextField(goalPlaceholder, text: $goal, axis: .vertical).lineLimit(1...3)
        } header: { Text("Wobei soll ich mitschauen?") }

        Section {
            Picker("Quelle", selection: $source) {
                ForEach(cameras, id: \.uniqueID) { d in
                    Label(d.localizedName + (CopilotCamera.isDeskView(d) ? " (von oben)" : ""), systemImage: "camera")
                        .tag(Optional(CopilotSourceChoice.camera(id: d.uniqueID)))
                }
                #if os(macOS)
                Label("Ganzer Bildschirm", systemImage: "display").tag(Optional(CopilotSourceChoice.screen))
                ForEach(windows, id: \.id) { w in
                    Label(w.title, systemImage: "macwindow").tag(Optional(CopilotSourceChoice.window(id: w.id, title: w.title)))
                }
                #endif
            }
            #if os(macOS)
            Button("Fensterliste aktualisieren") { Task { await loadSources() } }.font(.footnote)
            #endif
        } header: { Text("Wohin soll ich schauen?") } footer: {
            Text(sourceFooter)
        }

        Section {
            chattinessPicker($level)
            intervalRow(value: $interval, manual: $intervalManual,
                        standard: CopilotProfile.byID(profileID).defaultInterval(level))
        } header: { Text("Wie viel soll ich von mir aus sagen?") } footer: { Text(level.detail + " Ändern geht auch per Sprache: „kommentier mehr“, „sei ruhiger“, „nur wenn ich frage“.") }

        Section {
            Toggle("Freihändig (Gesprächsmodus)", isOn: $handsFree)
            Button {
                Task { await start() }
            } label: { Label(starting ? "Starte …" : "Mitschauen starten", systemImage: "eye") }
            .disabled(source == nil || starting)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        } footer: {
            Text("Halte mir etwas in die Kamera (ein Blatt, eine Zutat), dann gehe ich direkt darauf ein. Ich schaue nur an wichtigen Momenten genauer hin (Schritt fertig, etwas verändert, auf Frage, Hingehaltenes) und schicke dann ein einzelnes Bild an Claude – Gesichter werden vorher verpixelt, nichts wird gespeichert. Sag „schau mal“, „ist das richtig?“ oder „und jetzt?“, wenn du etwas wissen willst.")
        }
    }

    private var goalPlaceholder: String {
        switch profileID {
        case CopilotProfile.homework.id: return "z. B. „Mathe, Gleichungen umstellen“ (optional)"
        case CopilotProfile.baking.id: return "z. B. „Zimtschnecken nach Omas Rezept“ (optional)"
        default: return "Worum geht's? (optional)"
        }
    }

    private var sourceFooter: String {
        var t = "Die Wahl wird je Aufgabe gemerkt."
        #if os(macOS)
        t += " Beim Bildschirm sind OSKARs eigene Fenster, Passwortfelder und gesperrte Apps (Passwort-Manager, Nachrichten, Mail, Banking) nie im Bild."
        if cameras.contains(where: CopilotCamera.isDeskView) { t += " „Von oben“ ist die Schreibtischansicht – ideal fürs Heft." }
        #else
        t += " Tipp: Handy mit der Rückkamera auf einen Ständer stellen."
        #endif
        return t
    }

    private func loadSources() async {
        cameras = CopilotCamera.devices()
        #if os(macOS)
        windows = await CopilotScreen.windows()
        #endif
        if source == nil {
            source = CopilotSourceChoice.saved(for: profileID)
                ?? (profileID == CopilotProfile.homework.id ? cameras.first(where: CopilotCamera.isDeskView) : nil).map { .camera(id: $0.uniqueID) }
                ?? cameras.first.map { .camera(id: $0.uniqueID) }
                ?? .screen
        }
    }

    private func start() async {
        guard let source else { return }
        starting = true; error = nil
        defer { starting = false }
        level.save(for: CopilotProfile.byID(profileID))
        CopilotProfile.byID(profileID).manualInterval = intervalManual ? max(1, interval) : nil
        do {
            try await model.startCopilot(profile: CopilotProfile.byID(profileID), goal: goal, source: source, handsFree: handsFree)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func chattinessPicker(_ value: Binding<CopilotChattiness>) -> some View {
        Picker("Gesprächigkeit", selection: value) {
            ForEach(CopilotChattiness.allCases) { c in Text(c.title).tag(c) }
        }
        .pickerStyle(.segmented)
    }

    private func loadInterval() {
        let p = CopilotProfile.byID(profileID)
        intervalManual = p.manualInterval != nil
        interval = p.manualInterval ?? p.defaultInterval(level)
    }

    /// Sekunden zwischen den Blicken: Standard je Modus oder eigener Wert (mind. 1 s).
    private func intervalRow(value: Binding<Double>, manual: Binding<Bool>, standard: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Eigener Abstand zwischen den Blicken", isOn: Binding(get: { manual.wrappedValue }, set: { on in
                manual.wrappedValue = on
                if !on { value.wrappedValue = standard }
            }))
            HStack {
                Text("Alle")
                TextField("Sekunden", value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(1, $0) }),
                          format: .number.precision(.fractionLength(0...1)))
                    .frame(width: 60)
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                Stepper("", value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(1, $0) }),
                        in: 1...900, step: value.wrappedValue < 10 ? 1 : 5)
                    .labelsHidden()
                Text("Sekunden")
                Spacer()
                if !manual.wrappedValue { Text("Standard").font(.caption).foregroundStyle(.secondary) }
            }
            .disabled(!manual.wrappedValue)
            Text(manual.wrappedValue
                 ? "Fest alle \(Int(value.wrappedValue)) s (unverändertes Bild wird übersprungen). Kurze Abstände kosten mehr Anfragen; ein Blick dauert etwa 3–6 s."
                 : "Standard für diesen Modus: \(Int(standard)) s – in Wartephasen (Teig geht) schaue ich seltener, bei Aktivität sofort.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Läuft

    @ViewBuilder private var running: some View {
        Section {
            if let img = session.preview {
                Image(decorative: img, scale: 1)
                    .resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        if session.looking {
                            Label("schaut hin", systemImage: "eye.fill").font(.caption2.weight(.semibold))
                                .padding(6).background(.ultraThinMaterial, in: Capsule()).padding(8)
                        }
                    }
            }
            LabeledContent("Aufgabe", value: session.profile.title + (session.goal.isEmpty ? "" : " – \(session.goal)"))
            LabeledContent("Quelle", value: session.source.label)
            LabeledContent("Status", value: session.status)
            if !session.watchText.isEmpty { LabeledContent("Messwert", value: session.watchText) }
            if !session.nextStep.isEmpty {
                Label(EmotionText(session.nextStep).plain, systemImage: "arrow.right.circle.fill")
                    .font(.title3.weight(.semibold)).foregroundStyle(glow)
            }
            chattinessPicker(Binding(get: { session.chattiness }, set: { session.chattiness = $0 }))
            intervalRow(value: Binding(get: { session.checkInterval }, set: { session.checkInterval = $0 }),
                        manual: Binding(get: { session.intervalManual }, set: { session.intervalManual = $0 }),
                        standard: session.profile.defaultInterval(session.chattiness))
            LabeledContent("Modell", value: CopilotBrain.backendLabel)
            LabeledContent("Verbrauch", value: session.usageText)
        }
        if !session.steps.isEmpty {
            Section("Schritte") {
                ForEach(Array(session.steps.enumerated()), id: \.offset) { i, s in
                    Label(s, systemImage: i < session.stepIndex ? "checkmark.circle.fill" : (i == session.stepIndex ? "arrow.right.circle" : "circle"))
                        .foregroundStyle(i < session.stepIndex ? .secondary : .primary)
                }
            }
        }
        Section("Zuletzt") {
            // Bei Hausaufgaben nicht anzeigen – die Beobachtung kann die Lösung enthalten („… statt 8“)
            if !session.lastObservation.isEmpty, !session.profile.verifyErrors { Text(session.lastObservation).font(.callout) }
            if !session.lastSaid.isEmpty { Text("„\(EmotionText(session.lastSaid).plain)“").font(.callout).foregroundStyle(glow) }
        }
        Section {
            Button { Task { await model.copilotAsk("Schau mal – wie sieht's aus?") } } label: { Label("Jetzt hinschauen", systemImage: "eye") }
            Button(role: .destructive) { model.stopCopilot(); dismiss() } label: { Label("Mitschauen beenden", systemImage: "stop.circle") }
        }
    }
}
