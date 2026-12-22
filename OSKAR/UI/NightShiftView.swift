import SwiftUI

/// Einstellungen → Nachtschicht: Aufgaben, Ergebnisse mit offenen Entscheidungen, Verbrauch und Grenzen.
struct NightShiftView: View {
    @State private var shift = NightShift.shared
    @State private var draft = ""
    @State private var hint = ""
    @State private var hasKey = true

    @State private var auto = Prefs.nightShiftAuto
    @State private var from = Self.date(Prefs.nightShiftStart)
    @State private var until = Self.date(Prefs.nightShiftEnd)
    @State private var fast = Prefs.nightFastModel
    @State private var taskTokens = Prefs.nightTaskTokens
    @State private var taskRounds = Prefs.nightTaskRounds
    @State private var totalTokens = Prefs.nightTotalTokens
    @State private var totalRounds = Prefs.nightTotalRounds

    private var open: [NightTask] { shift.tasks.filter(\.isOpen) }
    private var closed: [NightTask] { shift.tasks.filter { !$0.isOpen }.sorted { ($0.finished ?? .distantPast) > ($1.finished ?? .distantPast) } }

    var body: some View {
        Form {
            if !hasKey {
                Section {
                    Label("Es ist kein Anthropic-Key hinterlegt. Ohne ihn läuft die Nachtschicht nicht – Aufgaben bleiben nur notiert.", systemImage: "key.slash")
                        .foregroundStyle(.orange)
                }
            }
            newTask
            if !open.isEmpty { openTasks }
            if !closed.isEmpty { results }
            timing
            limits
            Section {} footer: { Text(Self.honest) }
        }
        .formStyle(.grouped)
        .navigationTitle("Nachtschicht")
        .onAppear {
            hasKey = NightShift.hasKey
            shift.start()
        }
    }

    // MARK: Aufgaben

    private var newTask: some View {
        Section {
            TextField("Was soll OSKAR heute Nacht vorbereiten?", text: $draft, axis: .vertical)
                .lineLimit(1...5)
            HStack {
                Button("Für heute Nacht") { add(now: false) }
                Button("Jetzt anfangen") { add(now: true) }
                Spacer()
            }
            .buttonStyle(.borderless)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !hint.isEmpty { Text(hint).font(.callout).foregroundStyle(.secondary) }
        } header: { Text("Neue Aufgabe") } footer: {
            Text("Oder sag: „Kümmer dich heute Nacht um den Vergleich der Stromanbieter.“")
        }
    }

    private var openTasks: some View {
        Section {
            ForEach(open) { t in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: t.text).lineLimit(4)
                    if !t.note.isEmpty { Text(verbatim: t.note).font(.caption).foregroundStyle(.secondary) }
                    if t.rounds > 0 { usage(t) }
                    HStack(spacing: 16) {
                        if t.held {
                            Button("Wieder einplanen") { shift.resume(t.id) }
                        } else {
                            // Auch bei „wartet“: Eine begonnene Aufgabe pausiert, sobald jemand am Mac ist – gerade dann will man sie anhalten
                            Button("Anhalten") { shift.hold(t.id) }
                        }
                        if t.state != .running, !t.runNow { Button("Jetzt anfangen") { shift.startNow(t.id) } }
                        Spacer()
                        delete(t)
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                }
                .padding(.vertical, 2)
            }
        } header: { Text("Auf der Liste") } footer: {
            if !shift.status.isEmpty { Text(verbatim: shift.status) }
        }
    }

    private var results: some View {
        Section {
            ForEach(closed) { t in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        if let r = t.result {
                            if !r.decisions.isEmpty {
                                Text("Deine Entscheidung").font(.callout.weight(.semibold))
                                ForEach(Array(r.decisions.enumerated()), id: \.offset) { _, d in
                                    Label { Text(verbatim: d) } icon: { Image(systemName: "questionmark.circle").foregroundStyle(.orange) }
                                        .font(.callout)
                                }
                            }
                            Text(verbatim: r.text).font(.callout).textSelection(.enabled)
                            if !r.sources.isEmpty {
                                Text("Gelesene Seiten").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                ForEach(r.sources, id: \.url) { s in source(s) }
                            }
                        } else {
                            Text(verbatim: t.note).font(.callout)
                        }
                        usage(t)
                        HStack(spacing: 16) {
                            if let r = t.result { Button("Kopieren") { Self.copy(r) } }
                            Spacer()
                            delete(t)
                        }
                        .buttonStyle(.borderless)
                        .font(.callout)
                    }
                    .padding(.vertical, 4)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: symbol(t)).foregroundStyle(tint(t))
                            Text(verbatim: NightReport.title(t.text)).font(.body.weight(.medium))
                        }
                        if let s = t.result?.summary, !s.isEmpty { Text(verbatim: s).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                        if let d = t.finished { Text(d, format: .dateTime.weekday().day().month().hour().minute()).font(.caption2).foregroundStyle(.tertiary) }
                    }
                }
            }
        } header: { Text("Ergebnisse") } footer: { Text("Entwürfe und Funde, nur auf diesem Gerät gespeichert. Ausgeführt wurde davon nichts.") }
    }

    private func usage(_ t: NightTask) -> some View {
        Text("Verbrauch: etwa \(Self.tokens(t.tokens)) Tokens in \(t.rounds) \(t.rounds == 1 ? "Runde" : "Runden")"
             + (t.cachedTokens > 0 ? ", davon \(Self.tokens(t.cachedTokens)) aus dem Zwischenspeicher" : ""))
            .font(.caption2).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func source(_ s: NightSource) -> some View {
        if let u = URL(string: s.url), u.scheme == "https" {
            Link(destination: u) {
                Text(verbatim: "\(s.title) (\(u.host() ?? ""))").font(.caption).lineLimit(1)
            }
        }
    }

    private func delete(_ t: NightTask) -> some View {
        Button(role: .destructive) { shift.remove(t.id) } label: { Image(systemName: "trash") }
            .accessibilityLabel("„\(NightReport.title(t.text))“ löschen")
    }

    private func symbol(_ t: NightTask) -> String {
        switch t.result?.status {
        case .done?: t.result?.decisions.isEmpty == false ? "questionmark.circle.fill" : "checkmark.circle.fill"
        case .partial?: "circle.lefthalf.filled"
        default: "exclamationmark.circle"
        }
    }
    private func tint(_ t: NightTask) -> Color {
        t.result?.status == .done && t.result?.decisions.isEmpty == true ? .green : .orange
    }

    private func add(now: Bool) {
        hint = shift.enqueue(draft, now: now)
        draft = ""
    }

    // MARK: Einstellungen

    private var timing: some View {
        Section {
            Toggle("Nachts von selbst anfangen", isOn: $auto)
                .onChange(of: auto) { _, v in Prefs.nightShiftAuto = v }
            if auto {
                DatePicker("Ab", selection: $from, displayedComponents: .hourAndMinute)
                    .onChange(of: from) { _, v in Prefs.nightShiftStart = NightWindow.minute(of: v) }
                DatePicker("Bis", selection: $until, displayedComponents: .hourAndMinute)
                    .onChange(of: until) { _, v in Prefs.nightShiftEnd = NightWindow.minute(of: v) }
            }
            Toggle("Schnelles, kleines Modell", isOn: $fast)
                .onChange(of: fast) { _, v in Prefs.nightFastModel = v }
        } header: { Text("Zeit und Modell") } footer: {
            Text("Es läuft nur, was du ausdrücklich eingeplant hast. Was bis zum Ende nicht fertig ist, geht in der nächsten Nacht weiter.")
        }
    }

    private var limits: some View {
        Section {
            Stepper(value: $taskTokens, in: 50_000...1_000_000, step: 25_000) { row("Tokens pro Aufgabe", Self.tokens(taskTokens)) }
                .onChange(of: taskTokens) { _, v in Prefs.nightTaskTokens = v; totalTokens = max(totalTokens, v) }
            Stepper(value: $taskRounds, in: 3...40) { row("Runden pro Aufgabe", "\(taskRounds)") }
                .onChange(of: taskRounds) { _, v in Prefs.nightTaskRounds = v; totalRounds = max(totalRounds, v) }
            Stepper(value: $totalTokens, in: 50_000...4_000_000, step: 50_000) { row("Tokens pro Nacht", Self.tokens(totalTokens)) }
                .onChange(of: totalTokens) { _, v in if v < taskTokens { totalTokens = taskTokens } else { Prefs.nightTotalTokens = v } }
            Stepper(value: $totalRounds, in: 3...200) { row("Runden pro Nacht", "\(totalRounds)") }
                .onChange(of: totalRounds) { _, v in if v < taskRounds { totalRounds = taskRounds } else { Prefs.nightTotalRounds = v } }
            if shift.ledger.rounds > 0 {
                LabeledContent("Zuletzt verbraucht (Nacht)", value: "etwa \(Self.tokens(shift.ledger.tokens)) in \(shift.ledger.rounds) Runden")
            }
        } header: { Text("Grenzen") } footer: {
            Text("Eine Runde ist eine Anfrage an Claude. Gezählt wird, was die API als Verbrauch meldet, auch aus dem Zwischenspeicher gelesene Tokens. Vor jeder Anfrage prüft OSKAR, ob sie voraussichtlich noch in die Grenze passt. Was Tokens kosten, steht in deinem Anthropic-Konto.")
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).monospacedDigit() }
    }

    private static var honest: String {
        let common = "Nachts kann OSKAR nur lesen: im Internet suchen und Seiten öffnen (ohne Anmeldung), Kalender, Erinnerungen und Wetter ansehen. Er sendet, ändert, kauft und löscht nichts und nutzt weder Nachrichten noch Dateien noch den Rückblick. Sobald er private Daten gelesen hat, ist das Internet für diese Aufgabe gesperrt. Aufgabe und Gelesenes gehen zur Bearbeitung an Claude, Suchbegriffe an DuckDuckGo."
        #if os(iOS)
        return common + " Auf iPhone und iPad läuft die Nachtschicht nur, solange OSKAR geöffnet und der Bildschirm an ist – im Hintergrund hält iOS die App an."
        #else
        return common + " Der Mac muss wach und OSKAR geöffnet sein: Am Netzteil hält OSKAR ihn während der Arbeit wach, vorher und auf Akku nicht. Bist du aktiv, macht er Pause."
        #endif
    }

    // MARK: Helfer

    private static func tokens(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "de_DE"))) }

    private static func date(_ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
    }

    private static func copy(_ r: NightResult) {
        var s = r.text
        if !r.decisions.isEmpty { s += "\n\nOffene Entscheidungen:\n" + r.decisions.map { "– " + $0 }.joined(separator: "\n") }
        if !r.sources.isEmpty { s += "\n\nQuellen:\n" + r.sources.map { "– \($0.title): \($0.url)" }.joined(separator: "\n") }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }
}
