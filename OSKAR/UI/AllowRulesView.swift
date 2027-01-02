#if os(macOS)
import SwiftUI

/// Einstellungen → Computersteuerung → Immer erlaubt: Befehle, die ohne Rückfrage laufen. Ansehen, ändern, ergänzen, entfernen.
struct AllowRulesView: View {
    @State private var rules = AllowRules.all
    @State private var editing: AllowRules.Rule?
    @State private var clearing = false

    var body: some View {
        Form {
            Section {
                if rules.isEmpty {
                    Text("Noch nichts. Wähle in einer Rückfrage „Immer erlauben“ oder trag hier selbst etwas ein.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rules) { row($0) }
                Button { editing = .init(kind: .shell, value: "") } label: { Label("Hinzufügen …", systemImage: "plus") }
            } footer: {
                Text("Das führt OSKAR ohne Rückfrage aus. Nachrichten, Anrufe, Zahlungen und Zugangsdaten bestätigst du immer einzeln. Bei einer freigegebenen App fragt OSKAR weiter nach, bevor er etwas sendet oder löscht.")
            }
            if !rules.isEmpty {
                Section { Button("Alle entfernen …", role: .destructive) { clearing = true } }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Immer erlaubt")
        .onAppear {
            #if DEBUG
            if UserDefaults.standard.string(forKey: "oskarTestAllowShots") != nil { return }
            #endif
            rules = AllowRules.all
        }
        .sheet(item: $editing) { rule in
            AllowRuleEditor(rule: rule, isNew: !rules.contains { $0.id == rule.id }) { save($0) }
        }
        .confirmationDialog("Alle Erlaubnisse entfernen?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Alle entfernen", role: .destructive) { AllowRules.all = []; rules = [] }
        } message: { Text("OSKAR fragt dann wieder vor jedem dieser Befehle.") }
    }

    private func row(_ rule: AllowRules.Rule) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.value)
                    .font(rule.kind == .shell || rule.kind == .script ? .system(.body, design: .monospaced) : .body)
                    .lineLimit(3)
                    .help(rule.value)
                Text(detail(rule)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if rule.kind.editable {
                Button { editing = rule } label: { Image(systemName: "pencil") }
                    .help("Ändern").accessibilityLabel("\(rule.value) ändern")
            }
            Button { remove(rule) } label: { Image(systemName: "trash") }
                .help("Entfernen – OSKAR fragt wieder").accessibilityLabel("\(rule.value) entfernen")
        }
        .buttonStyle(.borderless)
    }

    private func detail(_ rule: AllowRules.Rule) -> String {
        let scope = switch rule.kind {
        case .shell: rule.wide ? "alles, was so anfängt" : rule.extra.isEmpty ? "nur genau so" : "nur genau so, im Ordner \(rule.extra)"
        case .script: "nur genau so"
        case .app: "außer Senden und Löschen"
        case .shortcut: "mit jeder Eingabe"
        case .tool: "solange der Code gleich bleibt"
        }
        return "\(rule.kind.label) · \(scope)"
    }

    private func save(_ rule: AllowRules.Rule) {
        var all = AllowRules.all
        if let i = all.firstIndex(where: { $0.id == rule.id }) { all[i] = rule }
        else if !all.contains(where: rule.same) { all.append(rule) }
        AllowRules.all = all
        rules = all
    }

    private func remove(_ rule: AllowRules.Rule) {
        AllowRules.all.removeAll { $0.id == rule.id }
        rules = AllowRules.all
    }
}

private struct AllowRuleEditor: View {
    @State var rule: AllowRules.Rule
    let isNew: Bool
    let save: (AllowRules.Rule) -> Void
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Immer erlauben" : "Erlaubnis ändern").font(.headline)
            if isNew {
                Picker("Art", selection: $rule.kind) {
                    ForEach(AllowRules.Kind.allCases.filter(\.editable)) { Text($0.label).tag($0) }
                }
                .onChange(of: rule.kind) { problem = nil }
            }
            TextField(prompt, text: $rule.value, axis: .vertical)
                .lineLimit(1...5)
                .font(rule.kind == .shell ? .system(.body, design: .monospaced) : .body)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onChange(of: rule.value) { problem = nil }
            Text(problem ?? hint)
                .font(.footnote)
                .foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sichern", action: commit).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var prompt: String {
        switch rule.kind {
        case .shell: "git commit *"
        case .app: "Mail"
        default: "Name des Kurzbefehls"
        }
    }

    private var hint: String {
        switch rule.kind {
        case .shell: "Ohne Sternchen gilt genau dieser Befehl. Mit „ *“ am Ende gilt alles, was so anfängt – verkettete Befehle und Systemordner fragen trotzdem."
        case .app: "Gilt für AppleScripts, die nur diese App ansprechen. Senden, Löschen und Beenden fragen trotzdem."
        default: "OSKAR kann nicht prüfen, was ein Kurzbefehl tut. Er gilt mit jeder Eingabe."
        }
    }

    private func commit() {
        let c = AllowRules.checked(rule.kind, rule.value)
        if let p = c.problem { problem = p; return }
        rule.value = c.value
        if rule.wide { rule.extra = "" }
        save(rule)
        dismiss()
    }
}

#if DEBUG
extension AllowRulesView {
    /// „-oskarTestAllowShots <Ordner>“: Rückfrage und Liste mit Beispielen als Bild ablegen, ohne etwas zu speichern.
    init(example: [AllowRules.Rule]) { _rules = State(initialValue: example) }

    static func shots(to folder: String) async {
        let preview = ActionPreview.make(question: "x", tool: "mac_applescript",
            input: ["script": "tell application \"Mail\"\n\tset r to reply m with opening window\n\tsave r\nend tell"])
        let rules: [AllowRules.Rule] = [.init(kind: .app, value: "Mail"), .init(kind: .shell, value: "git commit *"),
                                        .init(kind: .shell, value: "rm alt.txt", extra: "~/Downloads"), .init(kind: .shortcut, value: "Licht an")]
        let views: [(String, AnyView, NSSize)] = [
            ("rueckfrage", AnyView(ActionPreviewView(preview: preview, offerBrowser: false).frame(width: ActionPreviewView.width, height: 330).background(.black)), NSSize(width: ActionPreviewView.width, height: 330)),
            ("liste", AnyView(NavigationStack { AllowRulesView(example: rules) }), NSSize(width: 560, height: 480)),
            ("eintrag", AnyView(AllowRuleEditor(rule: .init(kind: .shell, value: "git commit *"), isNew: true) { _ in }.background(Color(nsColor: .windowBackgroundColor))), NSSize(width: 440, height: 250)),
        ]
        for (name, view, size) in views {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
            let w = NSWindow(contentRect: NSRect(origin: .init(x: -5000, y: -5000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = host
            w.orderBack(nil)
            try? await Task.sleep(for: .seconds(1.2))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            }
            w.close()
        }
        print("ALLOWSHOTS fertig")
    }
}
#endif
#endif
