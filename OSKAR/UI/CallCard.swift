#if os(macOS)
import SwiftUI

/// Laufender Anruf: Mitschrift, Rückfragen beantworten, übernehmen, auflegen.
struct CallCard: View {
    let accent: Color
    @State private var call = CallSession.shared
    @State private var message = ""
    @FocusState private var focused: Bool

    private var question: String? { if case .asking(let q) = call.phase { return q }; return nil }

    private var status: String {
        switch call.phase {
        case .idle: ""
        case .preparing: "Bereite den Anruf vor …"
        case .dialing: "Wähle … Fragt die Telefon-App nach, klick dort auf „Anrufen“."
        case .listening: "Hört zu"
        case .thinking: "Überlegt"
        case .speaking: "Spricht"
        case .asking: "Wartet auf deine Antwort"
        case .handedOver: "Du sprichst selbst"
        case .ending: "Beendet den Anruf …"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "phone.fill").foregroundStyle(accent)
                    .symbolEffect(.pulse, isActive: call.phase != .handedOver)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Telefoniere mit \(call.who)").font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(status).font(.footnote).foregroundStyle(.white.opacity(0.65))
                }
                Spacer(minLength: 12)
                if ![.preparing, .dialing, .ending, .handedOver].contains(call.phase) {
                    Button("Übernehmen") { call.takeOver() }
                        .help("OSKAR schweigt, du sprichst über dein Mikrofon weiter")
                }
                Button("Auflegen", role: .destructive) { call.hangUp() }.tint(.red).disabled(call.phase == .ending)
            }
            .buttonStyle(.bordered)
            if !call.lines.isEmpty || !call.partial.isEmpty { transcript }
            if let question {
                Text(question).font(.callout.weight(.semibold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
            if ![.preparing, .handedOver, .ending].contains(call.phase) {
                TextField(question == nil ? "Hinweis an OSKAR, z. B. „lieber vormittags“" : "Deine Antwort", text: $message)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { call.tell(message); message = "" }
            }
        }
        .padding(14)
        .frame(maxWidth: 520)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: question) { _, q in if q != nil { focused = true } }
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(call.lines) { row($0.who, $0.text) }
                if !call.partial.isEmpty { row(.other, call.partial).opacity(0.6) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: 200)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func row(_ who: CallSession.Line.Who, _ text: String) -> some View {
        switch who {
        case .note: Text(text).font(.footnote).foregroundStyle(.white.opacity(0.6))
        case .oskar: (Text("OSKAR  ").fontWeight(.semibold).foregroundStyle(accent) + Text(text).foregroundStyle(.white)).font(.callout).textSelection(.enabled)
        case .other: (Text("Gegenseite  ").fontWeight(.semibold).foregroundStyle(.white.opacity(0.7)) + Text(text).foregroundStyle(.white.opacity(0.9))).font(.callout).textSelection(.enabled)
        }
    }
}
#endif
