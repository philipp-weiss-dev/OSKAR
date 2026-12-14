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
    @State private var tuning = CopilotTuning.saved(for: .homework)
    @State private var manualStep = ""
    @State private var newStep = ""
    @State private var watchLabel = ""
    @State private var watchValue: Double = 0
    @State private var watchUnit = "g"
    @State private var recipeLoading = false
    @State private var recipeError: String?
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
            tuning = CopilotTuning.saved(for: CopilotProfile.byID(id))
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

        tuningSection($tuning, profile: CopilotProfile.byID(profileID), level: level)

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
        case CopilotProfile.baking.id: return "z. B. „Zimtschnecken“ oder ein Rezept-Link (wird exakt übernommen)"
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
        tuning.save(for: CopilotProfile.byID(profileID))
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

    private func loadRecipe(_ url: URL) async {
        recipeLoading = true; recipeError = nil
        defer { recipeLoading = false }
        do { _ = try await session.loadRecipe(url) } catch { recipeError = error.localizedDescription }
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

    // MARK: Überschreiben

    /// Alles, was OSKAR vorschlägt, lässt sich hier von Hand festlegen: Ziel, Schritte, aktueller und nächster Schritt,
    /// Messwert-Wache, Feinabstimmung.
    @ViewBuilder private var overrides: some View {
        Section {
            TextField("Ziel oder Rezept-Link", text: Binding(get: { session.goal }, set: { session.goal = $0 }), axis: .vertical).lineLimit(1...3)
            if let url = CopilotRecipe.link(in: session.goal), session.recipe?.url != url {
                Button { Task { await loadRecipe(url) } } label: { Label(recipeLoading ? "Lade Rezept …" : "Rezept exakt übernehmen", systemImage: "link") }
                    .disabled(recipeLoading)
            }
            if let error = recipeError { Text(error).font(.footnote).foregroundStyle(.red) }
            HStack {
                TextField("Eigener nächster Schritt", text: $manualStep)
                Button("Festlegen") { session.manualNextStep = manualStep.trimmingCharacters(in: .whitespaces); manualStep = "" }
                    .disabled(manualStep.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if session.manualNextStep != nil {
                Button("Nächsten Schritt wieder OSKAR überlassen") { session.manualNextStep = nil }.font(.footnote)
            }
        } header: { Text("Ziel und nächster Schritt") } footer: {
            Text("Ein eigener nächster Schritt gilt, bis es zum nächsten Schritt der Liste weitergeht.")
        }

        if let r = session.recipe {
            Section {
                ForEach(Array(r.ingredients.enumerated()), id: \.offset) { _, ing in Text(ing).font(.callout) }
            } header: { Text("Zutaten – \(r.title)\(r.yield.isEmpty ? "" : " (\(r.yield))")") } footer: {
                Text("Exakt übernommen von \(r.url.host ?? "der Seite").")
            }
        }
        Section {
            ForEach(Array(session.steps.enumerated()), id: \.offset) { i, step in
                HStack {
                    Button { session.setCurrentStep(i) } label: {
                        Image(systemName: i < session.stepIndex ? "checkmark.circle.fill" : (i == session.stepIndex ? "arrow.right.circle.fill" : "circle"))
                            .foregroundStyle(i == session.stepIndex ? glow : .secondary)
                    }
                    .buttonStyle(.plain).help("Hier bin ich gerade")
                    TextField("Schritt", text: Binding(get: { step }, set: { new in
                        var list = session.steps
                        guard i < list.count else { return }
                        list[i] = new
                        session.setSteps(list)
                    }))
                    .foregroundStyle(i < session.stepIndex ? .secondary : .primary)
                    Button { var list = session.steps; list.remove(at: i); session.setSteps(list) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundStyle(.red.opacity(0.8))
                }
            }
            .onMove { from, to in var list = session.steps; list.move(fromOffsets: from, toOffset: to); session.setSteps(list) }
            HStack {
                TextField("Schritt hinzufügen", text: $newStep)
                Button("Hinzufügen") { session.setSteps(session.steps + [newStep]); newStep = "" }
                    .disabled(newStep.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if session.stepsManual {
                Button("Schritte wieder OSKAR überlassen") { session.releaseSteps() }.font(.footnote)
            }
        } header: { Text("Schritte") } footer: {
            Text("Kreis antippen = da bin ich gerade. Bearbeitete Schritte übernimmt OSKAR, statt eigene vorzuschlagen.")
        }

        if !session.source.isScreen {
            Section {
                if let w = session.watchTarget {
                    LabeledContent("Wache", value: "\(w.label) \(CopilotSession.number(w.target)) \(w.unit)")
                    Button("Wache beenden", role: .destructive) { session.clearWatch() }
                }
                HStack {
                    TextField("Was (z. B. Mehl)", text: $watchLabel)
                    TextField("Ziel", value: $watchValue, format: .number).frame(width: 70).multilineTextAlignment(.trailing)
                    Picker("", selection: $watchUnit) {
                        ForEach(["g", "kg", "ml", "l", "°C"], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 80)
                    Button("Setzen") { session.setWatch(label: watchLabel.isEmpty ? "Ziel" : watchLabel, target: watchValue, unit: watchUnit) }
                        .disabled(watchValue <= 0)
                }
            } header: { Text("Messwert-Wache (Waage, Thermometer)") }
        }

        tuningSection(Binding(get: { session.tuning }, set: { session.tuning = $0 }), profile: session.profile, level: session.chattiness)
    }

    /// Feinabstimmung: jeder Wert wahlweise Standard oder eigener Wert.
    private func tuningSection(_ t: Binding<CopilotTuning>, profile: CopilotProfile, level: CopilotChattiness) -> some View {
        Section {
            optionalNumber("Ruhe bis „Schritt fertig“", t.settle, standard: level.settle(profile), unit: "s")
            optionalNumber("Pause zwischen Kommentaren", t.cooldown, standard: level.cooldown(profile), unit: "s")
            optionalNumber("Warten, ob Fehler selbst bemerkt wird", t.selfCorrection, standard: profile.selfCorrection, unit: "s")
            optionalNumber("Festhängen ansprechen nach", t.stuck, standard: profile.stuck, unit: "s")
            optionalNumber("Von selbst aufhören nach", t.autoStopMinutes, standard: 5, unit: "min")
            Toggle("Fehler mit starkem Modell nachprüfen", isOn: Binding(get: { t.wrappedValue.verifyErrors ?? profile.verifyErrors },
                                                                      set: { t.wrappedValue.verifyErrors = $0 }))
            Toggle("Gesichter verpixeln", isOn: Binding(get: { t.wrappedValue.blurFaces ?? true }, set: { t.wrappedValue.blurFaces = $0 }))
            TextField("Eigene Anweisung an OSKAR (z. B. „Mengen in Tassen“)", text: Binding(
                get: { t.wrappedValue.extraInstruction ?? "" },
                set: { t.wrappedValue.extraInstruction = $0.isEmpty ? nil : $0 }), axis: .vertical).lineLimit(1...3)
            if !t.wrappedValue.isEmpty {
                Button("Alles auf Standard") { t.wrappedValue = CopilotTuning() }.font(.footnote)
            }
        } header: { Text("Feinabstimmung") } footer: {
            Text("Leer bzw. „Standard“ = Wert des Modus. Eigene Werte werden je Aufgabe gemerkt.")
        }
    }

    private func optionalNumber(_ title: String, _ value: Binding<Double?>, standard: Double, unit: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("\(CopilotSession.number(standard))", value: Binding(
                get: { value.wrappedValue },
                set: { value.wrappedValue = $0.map { max(0, $0) } }), format: .number)
                .frame(width: 60).multilineTextAlignment(.trailing)
            Text(unit).foregroundStyle(.secondary)
            if value.wrappedValue != nil {
                Button { value.wrappedValue = nil } label: { Image(systemName: "arrow.uturn.backward.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Standard")
            }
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
            LabeledContent("Aufgabe", value: session.profile.title)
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
        if let offer = session.offeredTimer {
            Section {
                Button { Task { await model.copilotSetTimer() } } label: {
                    Label("Timer stellen: \(offer.label), \(offer.minutes) Min", systemImage: "timer")
                }
            }
        }
        overrides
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
