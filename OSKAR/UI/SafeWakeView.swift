import SwiftUI

/// Morning Briefing: Wecker verwalten (mehrere, je mit eigener Wiederholung und SafeWake) und Briefing testen.
struct SafeWakeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var store = AlarmStore.shared
    @State private var editing: WakeAlarm?
    @AppStorage("safeWakeMinutes") private var safeWakeMinutes = 1
    @State private var followUps = false
    @State private var stopMessage = ""
    #if os(macOS)
    @State private var macAlarms = MacAlarms.shared
    @AppStorage("alarmKeepsAwake") private var alarmKeepsAwake = true
    @State private var deleting: WakeAlarm?
    @State private var phoneAlarms = PhoneAlarms.shared
    @State private var editingPhone: WakeAlarm?
    @State private var phoneMessage = ""
    #endif

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("OSKAR weckt dich mit einem kurzen Briefing – erster Termin, Wetter mit Kleidungstipp und Erinnerungen – und startet danach einen zum Tag passenden Song. Inhalte und Musik stellst du in den Einstellungen ein.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                #if os(macOS)
                if macAlarms.adoptedCount > 0 {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(macAlarms.adoptedCount == 1
                                 ? "Ein Wecker aus deinem übernommenen Profil ist hier ausgeschaltet, damit er nicht unerwartet klingelt. Schalte ihn ein, wenn dich auch der Mac wecken soll."
                                 : "\(macAlarms.adoptedCount) Wecker aus deinem übernommenen Profil sind hier ausgeschaltet, damit sie nicht unerwartet klingeln. Schalte ein, was auch der Mac wecken soll.")
                                .font(.callout)
                            Button("Verstanden") { macAlarms.adoptedCount = 0 }
                        }
                    }
                }
                #endif

                if followUps || !stopMessage.isEmpty {
                    Section {
                        if followUps {
                            Button(role: .destructive) {
                                stopMessage = AlarmControl.stopFollowUps()
                                followUps = AlarmControl.hasFollowUps
                            } label: {
                                Label("Alle Nachwecker stoppen", systemImage: "alarm.waves.left.and.right")
                                    .font(.body.weight(.semibold))
                            }
                        }
                    } footer: {
                        Text(stopMessage.isEmpty ? Self.followUpHint : stopMessage)
                    }
                }

                Section {
                    if listed.isEmpty {
                        Button { editing = WakeAlarm() } label: {
                            Label("Ersten Wecker stellen", systemImage: "alarm")
                        }
                    }
                    ForEach(listed) { a in
                        HStack(spacing: 14) {
                            AlarmRow(alarm: a, glow: glow) { on in
                                Task { await store.setEnabled(a.id, on) }
                            }
                            #if os(macOS)
                            // Mit der Maus gibt es kein Wischen
                            Button { deleting = a } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help("Löschen")
                                .accessibilityLabel("Wecker \(a.timeText) löschen")
                            #endif
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editing = a }
                        .swipeActions {
                            Button(role: .destructive) { store.delete(a.id) } label: { Label("Löschen", systemImage: "trash") }
                        }
                        #if os(macOS)
                        .contextMenu {
                            Button("Bearbeiten …") { editing = a }
                            Button("Löschen …", role: .destructive) { deleting = a }
                        }
                        #endif
                    }
                    #if os(macOS)
                    if !listed.isEmpty {
                        Button { editing = WakeAlarm() } label: { Label("Wecker hinzufügen", systemImage: "plus") }
                    }
                    #endif
                } header: {
                    Text("Wecker")
                } footer: {
                    if !store.lastError.isEmpty {
                        Text(store.lastError).foregroundStyle(.orange)
                    } else if store.alarms.contains(where: \.safeWake) {
                        Text("SafeWake: Bleibst du nach dem Wecker liegen, klingelt \(safeWakeMinutes == 1 ? "eine Minute" : "\(safeWakeMinutes) Minuten") nach dem ersten Klingeln ein Nachwecker\(Self.unlessUsed). \(Self.adjustable), Töne, Inhalte und Musik: Einstellungen.")
                    }
                }

                #if os(macOS)
                phoneSection

                Section {
                    Toggle("Mac für Wecker wach halten", isOn: $alarmKeepsAwake)
                        .onChange(of: alarmKeepsAwake) { macAlarms.awakeSettingChanged() }
                } header: {
                    Text("Damit der Mac dich weckt")
                } footer: {
                    Text("Lass den Mac offen, am Netzteil und OSKAR geöffnet. Ein schlafender Mac klingelt zu spät oder gar nicht, denn aufwecken kann OSKAR ihn nicht. Mit dem Schalter schläft er am Netzteil ab 24 Stunden vor dem Wecker nicht von selbst ein, im Akkubetrieb erst ab einer Stunde vorher; der Bildschirm darf ausgehen. Schläft er schon früher ein, etwa übers Wochenende, weck ihn bis dahin einmal auf. Ist der Mac gesperrt, musst du ihn entsperren, um den Wecker zu stoppen. Ist OSKAR geschlossen, kommt nur eine Mitteilung mit Ton.")
                }
                #endif

                Section {
                    Button("Briefing jetzt testen") {
                        dismiss()
                        model.runSafeWake()
                    }
                }

                if let b = model.lastBriefing {
                    Section("Letztes Briefing") {
                        Text(EmotionText(b.briefing).plain).font(.callout)
                        if !b.song_query.isEmpty {
                            Label(b.song_query, systemImage: "music.note")
                            Text(b.song_reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Morning Briefing")
            .task {
                // Solange die Ansicht offen ist, regelmäßig prüfen, ob Nachwecker laufen
                while !Task.isCancelled {
                    followUps = AlarmControl.hasFollowUps
                    try? await Task.sleep(for: .seconds(3))
                }
            }
            #if os(macOS)
            .confirmationDialog("Wecker \(deleting?.timeText ?? "") löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { a in
                Button("Löschen", role: .destructive) { store.delete(a.id) }
            }
            .sheet(item: $editingPhone) { a in
                AlarmEditor(alarm: a, isNew: !phoneAlarms.entries.contains { $0.id == a.id }, glow: glow) { result in
                    phoneMessage = "Frage dein iPhone …"
                    Task {
                        switch result {
                        case .save(let updated): phoneMessage = await phoneAlarms.put(updated)
                        case .delete: phoneMessage = await phoneAlarms.remove(a.id)
                        }
                    }
                }
            }
            #endif
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { editing = WakeAlarm() } label: { Label("Wecker hinzufügen", systemImage: "plus") }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
            #endif
            .macSheetBar("Morning Briefing") { dismiss() }
            .sheet(item: $editing) { a in
                AlarmEditor(alarm: a, isNew: store.alarm(id: a.id) == nil, glow: glow) { result in
                    switch result {
                    case .save(let updated): Task { await store.upsert(updated) }
                    case .delete: store.delete(a.id)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    /// Am Mac ohne die Wecker, die nur einspringen, bis das iPhone sie hat – die stehen im eigenen Abschnitt.
    private var listed: [WakeAlarm] {
        #if os(macOS)
        return store.alarms.filter { !phoneAlarms.isWaiting($0.id) }
        #else
        return store.alarms
        #endif
    }

    #if os(macOS)
    private var phoneSection: some View {
        Section {
            ForEach(phoneAlarms.entries) { e in
                let a = phoneAlarms.current(e) ?? WakeAlarm(e.order)
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(a.timeText) · \(a.repeatText)\(a.label.isEmpty ? "" : " · \(a.label)")")
                        Text(phoneAlarms.stateText(e)).font(.caption)
                            .foregroundStyle(e.state == .confirmed ? Color.secondary : .orange)
                    }
                    Spacer()
                    if e.order.op == .set {
                        Button { editingPhone = a } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).help("Bearbeiten").accessibilityLabel("Wecker \(a.timeText) auf dem iPhone bearbeiten")
                        Button { phoneMessage = "Frage dein iPhone …"; Task { phoneMessage = await phoneAlarms.remove(e.id) } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Löschen").accessibilityLabel("Wecker \(a.timeText) auf dem iPhone löschen")
                    }
                }
            }
            Button { editingPhone = WakeAlarm() } label: { Label("Wecker fürs iPhone stellen", systemImage: "iphone") }
        } header: {
            Text("Auf dem iPhone")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !phoneMessage.isEmpty { Text(phoneMessage).foregroundStyle(.primary) }
                Text("Klingelt auch, wenn der Mac schläft. Zum Übertragen muss OSKAR auf dem gekoppelten iPhone kurz offen sein; bis es bestätigt, klingelt der Mac. Per Sprache: „Weck mich um 7 auf dem iPhone“. Wecker, die du am iPhone selbst gestellt hast, erscheinen hier nicht. Änderst oder löschst du dort einen Wecker vom Mac, erfährt der Mac es nicht.")
            }
        }
    }

    private static let followUpHint = "Hier beendest du alles, was noch einmal klingeln würde: Nachwecker und Schlummern. Das geht auch per Sprache: „Stopp die Nachwecker“."
    private static let unlessUsed = ", außer du benutzt inzwischen Tastatur oder Maus"
    private static let adjustable = "Frist"
    #else
    private static let followUpHint = "SafeWake prüft gerade, ob du aufgestanden bist. Hier beendest du die Kontrolle und alle Nachwecker sofort – auch per Sprache: „Stopp die Nachwecker“."
    private static let unlessUsed = ""
    private static let adjustable = "Frist, Signale"
    #endif
}

private struct AlarmRow: View {
    let alarm: WakeAlarm
    let glow: Color
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(alarm.timeText)
                    .font(.system(size: 40, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(alarm.enabled ? .primary : .secondary)
                HStack(spacing: 6) {
                    if !alarm.label.isEmpty {
                        Text(alarm.label).fontWeight(.medium)
                        Text("·")
                    }
                    Text(alarm.repeatText)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                if alarm.safeWake || alarm.briefing {
                    HStack(spacing: 10) {
                        if alarm.briefing {
                            HStack(spacing: 4) {
                                Image(systemName: "sun.horizon.fill")
                                Text("Briefing")
                            }
                        }
                        if alarm.safeWake {
                            HStack(spacing: 4) {
                                Image(systemName: "figure.stand")
                                Text("SafeWake")
                            }
                        }
                    }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(alarm.enabled ? glow : .secondary)
                }
            }
            Spacer()
            Toggle("Aktiv", isOn: Binding(get: { alarm.enabled }, set: onToggle))
                .labelsHidden()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        #if os(macOS)
        .accessibilityHint("Klicken zum Bearbeiten")
        #else
        .accessibilityHint("Antippen zum Bearbeiten")
        #endif
    }
}

private struct AlarmEditor: View {
    enum Result { case save(WakeAlarm), delete }
    enum RepeatMode: String, CaseIterable, Identifiable {
        case once = "Einmalig", daily = "Täglich", weekdays = "Werktags", weekend = "Wochenende", custom = "Eigene Tage"
        var id: String { rawValue }
    }

    @State var alarm: WakeAlarm
    let isNew: Bool
    let glow: Color
    let done: (Result) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: RepeatMode = .weekdays
    @State private var day = Date()
    @State private var confirmDelete = false

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: Date()) ?? Date()
        } set: { d in
            alarm.hour = Calendar.current.component(.hour, from: d)
            alarm.minute = Calendar.current.component(.minute, from: d)
            alarm.exact = nil // selbst gestellte Zeit gilt zur vollen Minute
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Uhrzeit", selection: time, displayedComponents: .hourAndMinute)
                        #if os(iOS)
                        .datePickerStyle(.wheel)
                        #endif
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                }

                Section {
                    Picker("Wiederholen", selection: $mode) {
                        ForEach(RepeatMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    switch mode {
                    case .once:
                        DatePicker("Datum", selection: $day, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                    case .custom:
                        HStack(spacing: 6) {
                            ForEach(1...7, id: \.self) { d in
                                let on = alarm.days.contains(d)
                                Button(WakeAlarm.dayNames[d - 1]) { toggleDay(d) }
                                    .buttonStyle(.plain)
                                    .font(.subheadline.weight(on ? .semibold : .regular))
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .background(on ? glow.opacity(0.35) : Color.secondary.opacity(0.12), in: Circle())
                                    .accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                    default:
                        EmptyView()
                    }
                }

                Section {
                    TextField("Bezeichnung (optional)", text: $alarm.label)
                    Toggle(isOn: $alarm.briefing) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Morning Briefing")
                                Text("Nach dem Wecker Briefing und Musik abspielen.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "sun.horizon.fill") }
                    }
                    Toggle(isOn: $alarm.safeWake) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("SafeWake")
                                Text("Prüft, ob du wirklich aufstehst – sonst klingelt ein Nachwecker.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "figure.stand") }
                    }
                    #if os(iOS)
                    .onChange(of: alarm.safeWake) { _, on in
                        guard on, #available(iOS 26.0, *) else { return }
                        WakeCheck.requestMotionPermission()
                        WakeCheck.requestNotificationPermission()
                    }
                    #endif
                }

                if !isNew {
                    Section {
                        Button("Wecker löschen", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "Neuer Wecker" : "Wecker bearbeiten")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { save() }
                        .disabled(mode == .custom && alarm.days.isEmpty)
                }
            }
            #endif
            .macSheetBar(isNew ? "Neuer Wecker" : "Wecker bearbeiten", doneLabel: "Sichern",
                         doneDisabled: mode == .custom && alarm.days.isEmpty, cancel: { dismiss() }) { save() }
            .confirmationDialog("Wecker löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { done(.delete); dismiss() }
            }
            .onAppear(perform: loadMode)
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 500)
        #endif
        .presentationDetents([.large])
    }

    private func loadMode() {
        let set = Set(alarm.days)
        if alarm.isOnce { mode = .once; day = alarm.date ?? alarm.nextFire() ?? Date() }
        else if set.count == 7 { mode = .daily }
        else if set == [1, 2, 3, 4, 5] { mode = .weekdays }
        else if set == [6, 7] { mode = .weekend }
        else { mode = .custom }
    }

    private func toggleDay(_ d: Int) {
        if let i = alarm.days.firstIndex(of: d) { alarm.days.remove(at: i) } else { alarm.days.append(d); alarm.days.sort() }
    }

    /// Mac: Der Wecker klingelt oder schlummert gerade und seine Zeit bleibt – dann nur die Optionen ändern.
    private var stillPending: Bool {
        #if os(macOS)
        guard let saved = AlarmStore.shared.alarm(id: alarm.id) else { return false }
        return saved.sameSchedule(as: alarm) && MacAlarms.shared.isPending(alarm.id)
        #else
        return false
        #endif
    }

    private func save() {
        switch mode {
        case .once:
            alarm.days = []; alarm.date = Calendar.current.startOfDay(for: day)
            if let e = alarm.exact, !Calendar.current.isDate(e, inSameDayAs: day) { alarm.exact = nil }
        case .daily: alarm.days = Array(1...7); alarm.date = nil
        case .weekdays: alarm.days = [1, 2, 3, 4, 5]; alarm.date = nil
        case .weekend: alarm.days = [6, 7]; alarm.date = nil
        case .custom: alarm.date = nil
        }
        if mode != .once { alarm.exact = nil }
        // Einmalig heute, aber Uhrzeit schon vorbei → morgen
        if mode == .once, alarm.nextFire() == nil, !stillPending {
            alarm.exact = nil
            alarm.date = Calendar.current.date(byAdding: .day, value: 1, to: alarm.date ?? Date())
        }
        alarm.enabled = true
        done(.save(alarm))
        dismiss()
    }
}
