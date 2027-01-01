import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var input = ""
    @State private var showSettings = false
    #if os(macOS)
    @State private var haru = HaruConversation.shared
    #endif
    @State private var showSafeWake = false
    @State private var showSimulation = false
    @State private var showCopilot = false
    @State private var copilot = CopilotSession.shared
    /// Textfeld ist standardmäßig versteckt – nach oben wischen zeigt es, nach unten wischen versteckt es.
    @State private var showInput = false
    @FocusState private var inputFocused: Bool
    @State private var browser = OskarBrowser.shared
    @State private var stage = CreationStage.shared
    @State private var store = CreationStore.shared
    @State private var board = SwarmBoard.shared
    #if os(iOS)
    @State private var camera = CameraRemote.shared
    #endif
    #if os(macOS)
    @State private var demo = Demonstrator.shared
    @State private var call = CallSession.shared
    #endif
    @State private var inputHeight: CGFloat = 0
    @AppStorage("chatHeight") private var chatHeight: Double = 460
    @AppStorage("chatFontSize") private var chatFontSize: Double = 15
    @AppStorage("chatFontDesign") private var chatFontDesign = "default"
    private var chatStyle: ChatStyle { ChatStyle(size: chatFontSize, design: ChatStyle.design(chatFontDesign)) }

    /// Akzentfarbe folgt der Wolke der sprechenden Persona (OSKAR: unverändert hellblau) – und wie sie dem Ton eines offenen Werks.
    private var accent: Color {
        if let t = CreationPalette.tone(stage.tone) {
            let a = CreationPalette(t).accent
            return Color(red: a.r, green: a.g, blue: a.b)
        }
        let c = model.personaColor
        guard c != .oskar else { return Color(red: 0.35, green: 0.65, blue: 1) }
        let a = c.mix(.white, 0.2)
        return Color(red: a.r, green: a.g, blue: a.b)
    }

    var body: some View {
        ZStack {
            #if os(iOS)
            // OSKARs Browser lebt auf iPhone/iPad unsichtbar hier, damit Seiten auch ohne Ansicht laufen.
            // Auf dem Mac läuft er ohne Fenster – im Fenster würde AppKit ihm alle Klicks geben.
            HiddenBrowserSlot()
            #endif
            SwarmView()
                .ignoresSafeArea()
                // Chat offen → Schwarm tritt weichgezeichnet in den Hintergrund
                .blur(radius: showInput && !stage.isOpen && !board.isOpen ? 14 : 0)
                .opacity(showInput && !stage.isOpen && !board.isOpen ? 0.7 : 1)
                // Doppelklick bricht den Denkprozess ab (muss vor dem Einzelklick stehen)
                .onTapGesture(count: 2) { model.cancelThinking() }
                .onTapGesture { model.tapToTalk() }
                #if DEBUG
                // Debug: langer Druck schaltet die Schwarm-Modi durch (zum Begutachten ohne Modell).
                .onLongPressGesture {
                    let all = SwarmMode.allCases
                    let i = all.firstIndex(of: SwarmSignal.shared.mode) ?? 0
                    SwarmSignal.shared.mode = all[(i + 1) % all.count]
                    if SwarmSignal.shared.mode == .speaking { SwarmSignal.shared.pulse(0.8) }
                }
                #endif

            VStack(spacing: 0) {
                topBar
                if model.voiceMode || model.simulation != nil { modeBanner.padding(.top, 6).transition(.opacity) }
                if copilot.active { copilotBanner.padding(.top, 6).transition(.opacity) }
                QuietCompanyBanner(accent: accent).padding(.top, 6)
                #if os(macOS)
                if call.isActive { CallCard(accent: accent).padding(.top, 6).transition(.opacity) }
                if demo.isRecording || demo.playing != nil { demoBanner.padding(.top, 6).transition(.opacity) }
                #endif
                if Self.isPhone {
                    // Unter Titel und Bannern am rechten Rand – die freie Fläche bleibt zum Antippen des Schwarms frei
                    if stage.isOpen { CreationStageView(accent: accent).padding(.trailing, 34).overlay(alignment: .topTrailing) { iconColumn } }
                    else if board.isOpen { SwarmBoardSlot().padding(.trailing, 34).overlay(alignment: .topTrailing) { iconColumn } }
                    else { Color.clear.overlay(alignment: .topTrailing) { iconColumn } }
                } else if stage.isOpen {
                    CreationStageView(accent: accent).padding(.top, 6)
                } else if board.isOpen {
                    SwarmBoardSlot().padding(EdgeInsets(top: 14, leading: 30, bottom: 14, trailing: 30))
                } else {
                    Spacer()
                }
                transcript
                    // Offener Chat reicht bis nach oben: Platz für die Icon-Spalte lassen
                    .padding(.trailing, Self.isPhone && showInput ? 44 : 0)
                if showInput {
                    inputBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    swipeHint
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showSafeWake) { SafeWakeView() }
        .sheet(isPresented: $showSimulation) { SimulationView() }
        .sheet(isPresented: $showCopilot) { CopilotView() }
        .sheet(isPresented: Bindable(model).showCreations) { CreationListView() }
        // Browser legt sich bildschirmfüllend über alles (kein Sheet)
        .overlay {
            if browser.showSheet {
                BrowserOverlay()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.3), value: browser.showSheet)
        #if os(iOS)
        // Kamera-Fernauslöser legt sich bildschirmfüllend über alles
        .overlay {
            if camera.isOpen {
                CameraRemoteView().transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: camera.isOpen)
        #endif
        #if os(iOS)
        // Vorschau heikler Aktionen – liegt über allem (auf dem Mac eigenes schwebendes Fenster)
        .overlay { ActionPreviewOverlay() }
        #endif
        .onAppear { if model.needsSetup { showSettings = true } }
        .contentShape(Rectangle())
        .simultaneousGesture(swipe) // überall auf dem Bildschirm wischbar
        .animation(.spring(duration: 0.35), value: showInput)
    }

    /// Hoch wischen → Textfeld zeigen, runter wischen → verstecken.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 30, coordinateSpace: .global)
            .onEnded { v in
                // Wischen und Ziehen im Werk gehört dem Werk
                guard !stage.isOpen || !stage.contentFrame.contains(v.startLocation) else { return }
                let dy = v.translation.height
                guard abs(dy) > abs(v.translation.width) else { return }
                if dy < -40 { showInput = true; inputFocused = true }
                if dy > 40 { inputFocused = false; showInput = false }
            }
    }

    private var swipeHint: some View {
        Capsule()
            .fill(.white.opacity(0.18))
            .frame(width: 44, height: 5)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityLabel("Nach oben wischen zum Tippen")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showInput = true; inputFocused = true }
    }

    private var topBar: some View {
        // Titel liegt unabhängig von den Knöpfen immer exakt in der Bildschirmmitte
        ZStack {
            VStack(spacing: 2) {
                Text(model.personaName.uppercased())
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .tracking(6)
                    .foregroundStyle(accent.opacity(0.8))
                if !model.backendLabel.isEmpty {
                    Text(model.backendLabel)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            // Auf dem iPhone ist die Zeile zu schmal, die Icons lägen über dem Titel → dort `iconColumn`
            if !Self.isPhone {
                HStack {
                    modeIcons
                    Spacer()
                    toolIcons
                }
            }
        }
        .padding(.top, 8)
    }

    private static var isPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    /// iPhone: alle Icons untereinander.
    private var iconColumn: some View {
        VStack(spacing: 0) {
            modeIcons
            toolIcons
        }
        .fixedSize()
    }

    @ViewBuilder private var modeIcons: some View {
        iconButton("sun.horizon", label: "Morning Briefing") { showSafeWake = true }
        iconButton(model.voiceMode ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right",
                   label: model.voiceMode ? "Gespräch beenden" : "Gesprächsmodus") { model.toggleVoiceMode() }
        iconButton("theatermasks", label: "Simulation") { showSimulation = true }
        iconButton(copilot.active ? "eye.fill" : "eye", label: "Mitschauen") { showCopilot = true }
    }

    @ViewBuilder private var toolIcons: some View {
        #if os(iOS)
        iconButton("camera", label: "Kamera-Fernauslöser") { Task { _ = await camera.run(.open(nil)) } }
        #endif
        if browser.used {
            iconButton(browser.isLoading ? "globe.badge.chevron.backward" : "globe", label: "OSKAR-Browser") { browser.showSheet = true }
        }
        if !store.all.isEmpty { iconButton("sparkles.rectangle.stack", label: "Werke") { model.showCreations = true } }
        iconButton("gearshape", label: "Einstellungen") { showSettings = true }
    }

    private var bannerText: String {
        #if os(macOS)
        if haru.isActive {
            if case .running = haru.state { return "Gespräch mit Haru – „Oskar, …“ für Aufträge, „Danke, das war's“ zum Beenden" }
            return haru.statusText
        }
        #endif
        return "Gespräch läuft – sag „Danke, das war's“"
    }

    /// Zeigt an, dass ein Gespräch oder eine Simulation läuft – mit Knopf zum Beenden.
    private var modeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: model.simulation != nil ? "theatermasks.fill" : "waveform")
                .foregroundStyle(accent)
            Text(model.simulation.map { "Simulation: \($0.title)" } ?? bannerText)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            if model.simulation != nil {
                Button("Feedback") { Task { await model.endSimulation(feedback: true) } }
                    .font(.footnote.weight(.semibold)).buttonStyle(.plain).foregroundStyle(accent)
                Button {
                    Task { await model.endSimulation(feedback: false); model.stopConversation() }
                } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).accessibilityLabel("Simulation abbrechen")
            } else {
                Button { model.stopConversation() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).accessibilityLabel("Gespräch beenden")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.white.opacity(0.08), in: Capsule())
        .animation(.easeOut(duration: 0.25), value: model.voiceMode)
    }

    /// Mitschauen läuft – mit Blick-Anzeige und Knopf zum Beenden.
    private var copilotBanner: some View {
        VStack(spacing: 6) {
        HStack(spacing: 10) {
            Image(systemName: copilot.looking ? "eye.fill" : "eye")
                .foregroundStyle(accent)
                .symbolEffect(.pulse, isActive: copilot.looking)
            Text("Schaue mit: \(copilot.profile.title) · \(copilot.source.label)")
                .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            Button("Details") { showCopilot = true }
                .font(.footnote.weight(.semibold)).buttonStyle(.plain).foregroundStyle(accent)
            Button { model.stopCopilot() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).accessibilityLabel("Mitschauen beenden")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.white.opacity(0.08), in: Capsule())
            if let offer = copilot.offeredTimer {
                Button { Task { await model.copilotSetTimer() } } label: {
                    Label("Timer: \(offer.label), \(offer.minutes) Min", systemImage: "timer")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.plain).foregroundStyle(accent)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.white.opacity(0.08), in: Capsule())
            }
            // Nächster Mikroschritt – groß, damit man ihn aus der Entfernung lesen kann (Küche, Schreibtisch)
            if !copilot.nextStep.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.right.circle.fill").foregroundStyle(accent)
                    Text(EmotionText(copilot.nextStep).plain)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                .transition(.opacity)
                .animation(.easeOut(duration: 0.3), value: copilot.nextStep)
                .accessibilityLabel("Als Nächstes: \(copilot.nextStep)")
            }
        }
    }

    #if os(macOS)
    /// Zuschauen bzw. Nachmachen läuft
    private var demoBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: demo.isRecording ? "record.circle" : "play.circle.fill")
                .foregroundStyle(demo.isRecording ? .red : accent)
            Text(demo.isRecording ? "Ich schaue zu · \(demo.steps.count) Schritte" : "Mache „\(demo.playing ?? "")“ nach")
                .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            if demo.isRecording {
                Button("Fertig") { Task { await model.finishDemo(speak: true) } }
                    .font(.footnote.weight(.semibold)).buttonStyle(.plain).foregroundStyle(accent)
                Button { model.cancelDemo() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).accessibilityLabel("Vorführung verwerfen")
            } else {
                Button("Stopp") { demo.stopPlayback = true }
                    .font(.footnote.weight(.semibold)).buttonStyle(.plain).foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.white.opacity(0.08), in: Capsule())
    }
    #endif

    private var transcript: some View {
        VStack(spacing: 8) {
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.footnote.monospaced())
                    .foregroundStyle(accent)
                    .transition(.opacity)
            }
            if !model.partial.isEmpty {
                Text(model.partial)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }
            // Chat-Verlauf nur zusammen mit dem Textfeld (nach Hochwischen)
            if showInput && !model.lines.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(chatItems) { item in
                            switch item {
                            case .line(let line): bubble(line).id(item.id)
                            case .steps(let steps):
                                ToolStepsView(steps: steps, accent: accent,
                                              active: model.isBusy && item.id == chatItems.last?.id)
                                    .id(item.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: stage.isOpen || board.isOpen ? min(chatHeight, 170) : chatHeight)
                .scrollIndicators(.hidden)
                .environment(\.chatStyle, chatStyle)
                .onChange(of: model.lines) { _, _ in
                    withAnimation { proxy.scrollTo(chatItems.last?.id, anchor: .bottom) }
                }
            }
            }
        }
        .frame(maxWidth: 640)
        .animation(.easeInOut(duration: 0.25), value: model.status)
        .animation(.easeOut(duration: 0.8), value: model.partial.isEmpty)
    }

    /// Verlauf für die Anzeige: aufeinanderfolgende Werkzeugaufrufe werden zu einem Block zusammengefasst.
    private enum ChatItem: Identifiable {
        case line(ChatLine)
        case steps([ChatLine])
        var id: UUID {
            switch self { case .line(let l): l.id; case .steps(let s): s[0].id }
        }
    }

    private var chatItems: [ChatItem] {
        var items: [ChatItem] = []
        for line in model.lines.suffix(80) {
            if line.role == .tool {
                if case .steps(let s) = items.last { items[items.count - 1] = .steps(s + [line]) }
                else { items.append(.steps([line])) }
            } else {
                items.append(.line(line))
            }
        }
        return Array(items.suffix(24))
    }

    private func bubble(_ line: ChatLine) -> some View {
        let copyable = line.role != .system
        // Kopier-Symbol innen in der oberen Ecke: bei OSKAR rechts, bei eigenen Nachrichten links.
        let corner: Alignment = line.role == .user ? .topLeading : .topTrailing
        return HStack(alignment: .bottom) {
            if line.role == .user { Spacer(minLength: 40) }
            Group {
                if line.photos.isEmpty {
                    if line.role == .oskar { oskarText(line.text) } else { Text(line.text) }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if line.role == .oskar { oskarText(line.text) } else { Text(line.text) }
                        photoStrip(line.photos)
                    }
                }
            }
            .font(line.role == .system ? chatStyle.font(0.82) : chatStyle.font())
            .foregroundStyle(line.role == .system ? .white.opacity(0.5) : .white.opacity(0.92))
            .padding(.horizontal, 12).padding(.vertical, 8)
            // Platz für das Symbol, damit es keinen Text überdeckt
            .padding(line.role == .user ? .leading : .trailing, copyable ? 20 : 0)
            .frame(minHeight: copyable ? 34 : nil)
            .overlay(alignment: corner) {
                if copyable {
                    // Kopiert den reinen Text (ohne Emotions-Marken).
                    CopyButton(text: line.role == .oskar ? EmotionText(BoardScript.readable(line.text)).plain : line.text)
                        .padding(5)
                }
            }
            .background(line.role == .user ? accent.opacity(0.22) : .white.opacity(line.role == .system ? 0.03 : 0.07),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .textSelection(.enabled)
            if line.role != .user { Spacer(minLength: 40) }
        }
    }

    /// Mitgeschickte Fotos als kleine Vorschaubilder; Antippen öffnet das Foto.
    private func photoStrip(_ urls: [URL]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(urls, id: \.self) { url in
                    Button {
                        #if os(macOS)
                        NSWorkspace.shared.open(url)
                        #endif
                    } label: {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.white.opacity(0.06)
                        }
                        .frame(width: 120, height: 90)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Foto öffnen")
                }
            }
        }
    }

    /// OSKAR-Antworten: Markdown sauber dargestellt. Tags in eckigen Klammern werden nicht angezeigt –
    /// sie steuern nur Schwarm und Stimmlage.
    private func oskarText(_ raw: String) -> some View {
        MarkdownText(text: EmotionText(BoardScript.readable(raw)).plain)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            // Wächst mit dem Text bis zu 8 Zeilen, danach scrollt das Feld vertikal.
            // Return schickt ab, Shift+Return macht eine neue Zeile.
            ZStack(alignment: .topLeading) {
                // Unsichtbarer Messtext: bestimmt die Höhe des Editors.
                Text(input.isEmpty ? " " : input + (input.hasSuffix("\n") ? " " : ""))
                    .font(chatStyle.font())
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inputHeight = $0 }

                TextEditor(text: $input)
                    .font(chatStyle.font())
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.automatic)
                    .focused($inputFocused)
                    // Beim Tippen schaut der Schwarm kurz nach unten zum Eingabefeld – wie jemand, der mitliest
                    .onChange(of: input) { _, _ in
                        SwarmSignal.shared.look(at: SIMD2(0, -0.9), hold: 1.2)
                        #if os(macOS)
                        CloneVoiceServer.shared.warmIfIdle()   // Tippen → Stimme schon mal bereit machen
                        #endif
                    }
                    .frame(height: min(max(inputHeight, lineHeight), lineHeight * 8))
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        submit()
                        return .handled
                    }

                if input.isEmpty {
                    Text("Frag OSKAR …")
                        .font(chatStyle.font())
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

            if !input.isEmpty {
                circleButton("arrow.up", filled: true, label: "Senden", action: submit)
            }
        }
        .frame(maxWidth: 640)
        .padding(.top, 8)
    }

    /// Höhe einer Zeile in der gewählten Chat-Schrift (für Mindest- und Maximalhöhe des Eingabefelds).
    private var lineHeight: CGFloat { (chatFontSize * 1.3).rounded(.up) }

    private func submit() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let t = input
        input = ""
        model.submitTyped(t)
    }

    private func iconButton(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle()) // ganze 44×44-Fläche tippbar, nicht nur die Symbol-Linien
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func circleButton(_ name: String, filled: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(filled ? .black : .white)
                .frame(width: 44, height: 44)
                .background(filled ? accent : .white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

#Preview {
    RootView().environment(AppModel())
}
