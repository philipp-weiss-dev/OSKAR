import SwiftUI

/// Personas verwalten: OSKAR ist der Standard, weitere holt man im Gespräch per Namen dazu.
struct PersonasView: View {
    @State private var personas = Personas.all
    @State private var activeID = Personas.active.id
    @State private var startID = Personas.startID
    /// Gerade angelegte Persona → direkt öffnen.
    @State private var newID: String?

    var body: some View {
        Form {
            Section {
                Picker("Beim Start", selection: $startID) {
                    ForEach(personas) { Text($0.name).tag($0.id) }
                }
                .onChange(of: startID) { old, id in
                    guard id != Personas.startID else { return }
                    Personas.startID = id
                    // Spricht gerade die bisherige Start-Persona, übernimmt die neue sofort
                    if Personas.active.id == old { Personas.activate(id) }
                    reload()
                }
            } footer: {
                Text("Diese Persona meldet sich beim Programmstart und nach jedem Gespräch. Das App-Icon nimmt ihre Farbe an.")
            }

            Section {
                ForEach(personas) { p in
                    NavigationLink {
                        PersonaEditView(id: p.id) { reload() }
                    } label: { row(p) }
                        .contextMenu {
                            if p.id != startID {
                                Button("Beim Start verwenden") { startID = p.id }
                            }
                            if !p.isDefault {
                                Button("Löschen", role: .destructive) { delete(p.id) }
                            }
                        }
                }
                .onDelete { idx in
                    for i in idx where !personas[i].isDefault { delete(personas[i].id) }
                }
                Button {
                    let used = Set(personas.map(\.color))
                    let color = Persona.RGB.presets.map(\.rgb).first { !used.contains($0) } ?? Persona.RGB.presets[3].rgb
                    let p = Persona(name: freeName(), color: color)
                    Personas.save(p)
                    reload()
                    newID = p.id
                } label: {
                    Label("Neue Persona", systemImage: "plus.circle.fill")
                }
            } footer: {
                Text("OSKAR ist die Basis: Seine Einstellungen gelten überall, wo eine Persona „Wie OSKAR“ nutzt, und seine Wolke bleibt blau. Andere Personas rufst du beim Namen oder sagst einfach, mit wem du reden willst. Nach einem Gespräch und beim nächsten Start spricht wieder die Persona „Beim Start“.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Personas")
        .navigationDestination(isPresented: Binding(get: { newID != nil }, set: { if !$0 { newID = nil } })) {
            if let id = newID { PersonaEditView(id: id) { reload() } }
        }
        .onAppear { reload() }
    }

    private func row(_ p: Persona) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(RadialGradient(colors: [Color(red: p.color.mix(.white, 0.55).r, green: p.color.mix(.white, 0.55).g, blue: p.color.mix(.white, 0.55).b),
                                              Color(red: p.color.r, green: p.color.g, blue: p.color.b)],
                                     center: .center, startRadius: 0, endRadius: 14))
                .frame(width: 26, height: 26)
                .shadow(color: Color(red: p.color.r, green: p.color.g, blue: p.color.b).opacity(0.6), radius: 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name).font(.body.weight(.medium))
                    if p.isDefault { badge("Basis") }
                    if p.id == startID { badge("beim Start") }
                    if p.id == activeID && !p.isDefault { badge("spricht gerade") }
                }
                Text(p.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func badge(_ s: String) -> some View {
        Text(s)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.secondary.opacity(0.18), in: Capsule())
    }

    private func reload() {
        personas = Personas.all
        activeID = Personas.active.id
        startID = Personas.startID
    }

    private func delete(_ id: String) {
        Personas.remove(id)
        reload()
    }

    private func freeName() -> String {
        let names = Set(personas.map { $0.name.lowercased() })
        var n = 1
        while names.contains(n == 1 ? "neue persona" : "neue persona \(n)") { n += 1 }
        return n == 1 ? "Neue Persona" : "Neue Persona \(n)"
    }
}

/// Eine Persona einstellen. Änderungen gelten sofort; die Wolke oben zeigt die Farbe, „Anhören“ die Stimme.
struct PersonaEditView: View {
    let id: String
    var onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var p: Persona
    @State private var cloneVoices = CloneVoice.all()
    @State private var confirmDelete = false
    private let language = Prefs.language

    init(id: String, onChange: @escaping () -> Void) {
        self.id = id
        self.onChange = onChange
        _p = State(initialValue: Personas.all.first { $0.id == id } ?? .oskar)
    }

    var body: some View {
        Form {
            Section {
                IsolatedSwarmView()
                    .frame(height: 170)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .listRowInsets(EdgeInsets())
            }

            Section {
                if p.isDefault {
                    LabeledContent("Name", value: "OSKAR")
                } else {
                    TextField("Name", text: $p.name)
                        .autocorrectionDisabled()
                }
                colorRow
            } header: { Text("Name und Wolke") } footer: {
                Text(p.isDefault ? "OSKAR ist die Basis-Persona – seine Wolke bleibt blau. Wer beim Start spricht, legst du in der Personas-Liste fest."
                                 : "Unter diesem Namen rufst du \(displayName) im Gespräch. Wähle am besten einen Namen, der nicht auch ein gewöhnliches Wort ist.")
            }

            Section {
                Picker("Gehirn", selection: $p.engine) {
                    if !p.isDefault { Text("Wie OSKAR").tag("") }
                    ForEach(AIEngine.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .onChange(of: p.engine) { old, new in
                    // Modell gehört zum Gehirn – bei Wechsel zwischen Claude und KIT zurücksetzen
                    if !p.isDefault, (old == AIEngine.kit.rawValue) != (new == AIEngine.kit.rawValue) { p.model = "" }
                }
                if p.engine == AIEngine.kit.rawValue && !p.isDefault {
                    TextField("KIT-Modell (leer = wie OSKAR)", text: $p.model)
                        .autocorrectionDisabled()
                } else if p.engine != AIEngine.local.rawValue {
                    Picker("Claude-Modell", selection: $p.model) {
                        if !p.isDefault { Text("Wie OSKAR").tag("") }
                        Text("Claude Opus 5.5 (klügstes)").tag("claude-opus-5-5")
                        Text("Claude Sonnet 5.5 (schneller)").tag("claude-sonnet-5-5")
                        Text("Claude Haiku 5.5 (am schnellsten)").tag("claude-haiku-5-5")
                    }
                }
            } header: { Text("Modell") } footer: {
                Text(p.isDefault ? "Gilt für OSKAR und alle Personas, die „Wie OSKAR“ nutzen. Bei „Automatisch“ antwortet erst das lokale Modell, dann KIT, dann Claude."
                                 : "Hat \(displayName) ein eigenes Claude-Modell, nutzt sie es auch für schnelle Plauder-Runden.")
            }

            Section {
                Picker("Stimme", selection: $p.voiceID) {
                    if !p.isDefault { Text("Wie OSKAR").tag("") }
                    Text(ThorstenVoice.isAvailable && !language.hasPrefix("en") ? "Automatisch (Thorsten)" : "Automatisch (beste)")
                        .tag(p.isDefault ? "" : Persona.autoVoice)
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
                Button("Anhören") { listen() }
            } header: { Text("Stimme") } footer: {
                #if os(macOS)
                Text("Eigene Stimmen nimmst du unter Einstellungen → Stimme → Eigene Stimmen auf.")
                #endif
            }

            Section {
                NavigationLink {
                    PersonalityView(p.personality, name: displayName, color: p.color) { new in p.personality = new }
                } label: {
                    LabeledContent("Persönlichkeit", value: p.personality.summary)
                }
            }

            Section {
                TextEditor(text: $p.prompt)
                    .frame(minHeight: 130)
                    .font(.body)
                    .overlay(alignment: .topLeading) {
                        if p.prompt.isEmpty {
                            Text(p.isDefault ? "z. B. Du kennst dich besonders gut mit Fahrrädern aus."
                                             : "z. B. Du bist eine geduldige Spanischlehrerin. Sprich mit mir Spanisch auf A2-Niveau und korrigiere Fehler sanft.")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8).padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
            } header: { Text("System-Prompt") } footer: {
                Text("Rolle, Wissen und Regeln in deinen Worten. Kommt zu OSKARs Grundregeln (Werkzeuge, Ehrlichkeit, Sicherheit) hinzu und geht dem allgemeinen Stil vor.")
            }

            if !p.isDefault {
                Section {
                    Button("Jetzt mit \(displayName) sprechen") {
                        Personas.activate(p.id)
                        onChange()
                    }
                    .disabled(Personas.active.id == p.id)
                    Button("Persona löschen", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(displayName)
        .onChange(of: p) { _, new in
            Personas.save(new)
            SwarmSignal.shared.previewColor = new.color
            Personas.previewVoiceID = new.effectiveVoiceID
            onChange()
        }
        .onChange(of: p.voiceID) { _, _ in warmCloneVoice() }
        .onAppear {
            cloneVoices = CloneVoice.all()
            SwarmSignal.shared.previewColor = p.color
            Personas.previewVoiceID = p.effectiveVoiceID
            SwarmSignal.shared.feel(p.personality.mood, hold: 4)
            warmCloneVoice()
        }
        .onDisappear {
            SwarmSignal.shared.previewColor = nil
            Personas.previewVoiceID = nil
            #if os(macOS)
            CloneVoiceServer.shared.prepareIfSelected()
            #endif
        }
        .alert("\(displayName) löschen?", isPresented: $confirmDelete) {
            Button("Löschen", role: .destructive) {
                Personas.remove(p.id)
                onChange()
                dismiss()
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Name, Anweisungen und Einstellungen dieser Persona werden entfernt. Eigene Stimmen bleiben erhalten.")
        }
    }

    private var displayName: String {
        let n = p.name.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "Persona" : n
    }

    @ViewBuilder private var colorRow: some View {
        if p.isDefault {
            LabeledContent("Wolke", value: "Blau (fest)")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Wolke")
                HStack(spacing: 10) {
                    ForEach(Persona.RGB.presets, id: \.name) { preset in
                        let on = p.color == preset.rgb
                        Button { withAnimation { p.color = preset.rgb } } label: {
                            Circle()
                                .fill(Color(red: preset.rgb.r, green: preset.rgb.g, blue: preset.rgb.b))
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(.white, lineWidth: on ? 2.5 : 0))
                                .shadow(color: Color(red: preset.rgb.r, green: preset.rgb.g, blue: preset.rgb.b).opacity(on ? 0.8 : 0), radius: 5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                    ColorPicker("Eigene Farbe", selection: customColor, supportsOpacity: false)
                        .labelsHidden()
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// Freie Farbwahl ↔ RGB der Persona.
    private var customColor: Binding<Color> {
        Binding(get: { Color(red: p.color.r, green: p.color.g, blue: p.color.b) },
                set: { c in
                    let r = c.resolve(in: EnvironmentValues())
                    p.color = Persona.RGB(r: Double(r.red), g: Double(r.green), b: Double(r.blue))
                })
    }

    private func warmCloneVoice() {
        #if os(macOS)
        if CloneVoice.voice(for: p.effectiveVoiceID) != nil { CloneVoiceServer.shared.start() }
        #endif
    }

    private func listen() {
        let en = language.hasPrefix("en")
        let text = en ? "Hi, I'm \(displayName). Nice to meet you!"
                      : "Hallo, ich bin \(displayName). [freude] Schön, dich kennenzulernen!"
        Personas.previewVoiceID = p.effectiveVoiceID
        Task { await SpeechOutput.shared.speak(text) }
    }
}
