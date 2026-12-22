import SwiftUI

/// Ein Wesen, mehrere Geräte: einschalten, koppeln, entkoppeln.
struct DevicesView: View {
    @State private var handoff = Handoff.shared
    @State private var on = Prefs.devicesOn
    @State private var mic = Prefs.devicesMic
    @State private var follow = Prefs.devicesFollow
    #if os(iOS)
    @State private var alarms = Prefs.devicesAlarms
    #endif
    @State private var typed = ""
    @State private var removing: LinkedDevice?
    #if os(macOS)
    @State private var syncing = false
    @State private var syncResult = ""
    #endif

    var body: some View {
        Form {
            Section {
                Toggle("OSKAR kommt mit", isOn: $on)
                    .onChange(of: on) { _, v in handoff.setEnabled(v) }
                if on { statusRow }
            } footer: {
                Text("Sag „komm mit aufs Handy“ oder „geh auf den Mac“: OSKAR fliegt hier hinaus und macht auf dem anderen Gerät mitten im Gespräch weiter. Dafür müssen beide im selben WLAN sein und OSKAR dort offen. Das iPhone ist nur erreichbar, solange OSKAR im Vordergrund ist – bei gesperrtem Bildschirm oder in einer anderen App kommt er nicht an.")
            }

            if on {
                if !handoff.devices.isEmpty {
                    Section {
                        ForEach(handoff.devices) { d in
                            HStack {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(d.kind.label)
                                        Text("Gekoppelt am \(d.added.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                } icon: { Image(systemName: d.kind.symbol) }
                                Spacer()
                                Button("Entkoppeln", role: .destructive) { removing = d }
                                    .buttonStyle(.borderless)
                            }
                        }
                    } header: { Text("Gekoppelte Geräte") } footer: {
                        Text("Entkoppeln löscht den Schlüssel auf diesem Gerät, danach kommt keins mehr zum anderen durch. Entferne den Eintrag auch auf dem anderen Gerät.")
                    }
                }

                #if os(macOS)
                if handoff.phone != nil {
                    Section {
                        HStack {
                            Button("iPhone öffnen und abgleichen") {
                                syncing = true; syncResult = ""
                                Task { syncResult = await PhoneSync.run().replacingOccurrences(of: "Fehler: ", with: ""); syncing = false }
                            }
                            .disabled(syncing)
                            Spacer()
                            if syncing { ProgressView().controlSize(.small) }
                        }
                        if !syncResult.isEmpty { Text(syncResult).foregroundStyle(.secondary) }
                    } footer: {
                        Text("Öffnet OSKAR auf dem entsperrten iPhone und überträgt wartende Wecker – oder sag „synchronisiere mit dem iPhone“. Braucht Xcode auf diesem Mac und den Entwicklermodus auf dem iPhone, aber nicht die iPhone-Synchronisierung von Apple.")
                    }
                }
                #endif

                pairingSection

                Section {
                    Toggle("Mikrofon beim Ankommen einschalten", isOn: $mic)
                        .onChange(of: mic) { _, v in Prefs.devicesMic = v }
                    #if os(macOS)
                    Toggle("Beim Weggehen von selbst mitkommen", isOn: $follow)
                        .onChange(of: follow) { _, v in Prefs.devicesFollow = v }
                    #endif
                    #if os(iOS)
                    Toggle("Wecker vom Mac annehmen", isOn: $alarms)
                        .onChange(of: alarms) { _, v in Prefs.devicesAlarms = v }
                    #endif
                } header: { Text("Verhalten") } footer: {
                    #if os(macOS)
                    Text("Mikrofon: Lief drüben der Gesprächsmodus, hört OSKAR hier gleich weiter zu. Gilt nur für diesen Mac.\nVon selbst mitkommen: Merkt die Anwesenheit, dass du gehst, zieht ein laufendes Gespräch aufs iPhone um – wenn OSKAR dort gerade offen ist. Braucht „Anwesenheit“.")
                    #else
                    Text("Lief am Mac der Gesprächsmodus, hört OSKAR hier gleich weiter zu. Gilt nur für dieses Gerät.\nWecker: Sag am Mac „Weck mich um 7 auf dem iPhone“, während OSKAR hier offen ist. Danach klingelt es hier auch bei geschlossener App. Deine eigenen Wecker kann der Mac weder sehen noch ändern. Braucht iOS 26.")
                    #endif
                }

                Section { } footer: {
                    Text("Mit hinüber gehen nur die letzten sichtbaren Sätze, die Persona, die Sprache und ob ihr gerade gesprochen habt – verschlüsselt, direkt von Gerät zu Gerät. Schlüssel, Passwörter, Bilder, Werkzeug-Ergebnisse und Rewind bleiben, wo sie sind. Stellst du vom Mac aus einen iPhone-Wecker, gehen nur dessen Zeit, Bezeichnung und Optionen mit.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Geräte")
        .onDisappear { handoff.cancelPairing() }
        .confirmationDialog("\(removing?.kind.label ?? "Gerät") entkoppeln?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { d in
            Button("Entkoppeln", role: .destructive) { handoff.unpair(d.id) }
        } message: { d in
            #if os(macOS)
            if PhoneAlarms.shared.hasAlarms(on: d.id) {
                Text("Dort stehen noch Wecker von diesem Mac. Sie klingeln weiter, und du kannst sie danach nur noch auf dem Gerät selbst löschen.")
            }
            #endif
        }
    }

    // MARK: Teile

    private var statusRow: some View {
        let (text, symbol, color): (String, String, Color) = switch handoff.status {
        case .off: ("Aus", "circle", .secondary)
        case .noPeers: ("Noch kein Gerät gekoppelt", "link", .secondary)
        case .starting: ("Einen Moment …", "circle.dotted", .secondary)
        case .ready: ("Bereit für gekoppelte Geräte", "checkmark.circle.fill", .green)
        case .waiting: ("Wartet auf das WLAN", "wifi.exclamationmark", .orange)
        case .denied: ("Kein Zugriff aufs lokale Netzwerk", "exclamationmark.triangle.fill", .orange)
        case .background: ("Pausiert im Hintergrund", "pause.circle", .secondary)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Label(text, systemImage: symbol).foregroundStyle(color)
            if handoff.status == .denied {
                #if os(macOS)
                Text("Erlaube OSKAR in den Systemeinstellungen unter Datenschutz & Sicherheit ▸ Lokales Netzwerk und schalte hier einmal aus und ein.")
                    .foregroundStyle(.secondary)
                #else
                Text("Erlaube OSKAR in den Einstellungen unter Datenschutz & Sicherheit ▸ Lokales Netzwerk.")
                    .foregroundStyle(.secondary)
                #endif
            }
        }
        .font(.footnote)
    }

    @ViewBuilder private var pairingSection: some View {
        Section {
            switch handoff.pairing {
            case .showing(let code, let until):
                VStack(spacing: 8) {
                    Text(code)
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .textSelection(.enabled)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    HStack(spacing: 4) {
                        Text("Gilt noch")
                        Text(timerInterval: Date()...max(until, Date()), countsDown: true).monospacedDigit()
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                Button("Abbrechen") { handoff.cancelPairing() }
            case .searching:
                HStack { ProgressView().controlSize(.small); Text("Suche das andere Gerät …") }
                Button("Abbrechen") { handoff.cancelPairing() }
            case .idle, .done, .failed:
                Button("Code anzeigen") { handoff.showCode() }
                HStack {
                    TextField("Code vom anderen Gerät", text: $typed)
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .onSubmit(connect)
                    Button("Koppeln", action: connect)
                        .buttonStyle(.borderless)
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if case .done(let t) = handoff.pairing {
                    Label(t, systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                } else if case .failed(let t) = handoff.pairing {
                    Label(t, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: { Text("Koppeln") } footer: {
            Text("Schalte „OSKAR kommt mit“ auf beiden Geräten ein und öffne auf beiden diese Seite. Eins zeigt den Code, auf dem anderen tippst du ihn ein. Er gilt einmal und nur drei Minuten.")
        }
    }

    private func connect() {
        let code = typed
        typed = ""
        handoff.enterCode(code)
    }
}
