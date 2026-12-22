import SwiftUI

/// Erklärung eines Skripts unter der Rückfrage: feste Höhe, damit das Fenster nur einmal wächst.
struct ScriptExplanationView: View {
    static let height: CGFloat = 300
    let explainer: ScriptExplainer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch explainer.state {
                case .reading: progress("OSKAR liest das Skript …")
                case .checking: progress("Prüft die Erklärung noch einmal am Skript …")
                case .failed(let why):
                    Text(why).foregroundStyle(warn)
                    Button("Nochmal versuchen") { explainer.start() }.buttonStyle(.bordered)
                case .done(let e): explanation(e)
                }
                if !explainer.findings.isEmpty { findings }
            }
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.92))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .textSelection(.enabled)
        }
        .frame(height: Self.height)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    private let warn = Color(red: 1, green: 0.7, blue: 0.4)

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text) }
    }

    @ViewBuilder private func explanation(_ e: ScriptExplainer.Explanation) -> some View {
        if e.check == .disputed {
            label("Achtung: Nicht alles ließ sich bestätigen. Im Zweifel nicht ausführen.", "exclamationmark.triangle.fill", warn)
        }
        Text(e.summary).font(.system(size: 14, weight: .semibold))
        ForEach(e.doubts, id: \.self) { label($0, "exclamationmark.triangle", warn) }
        ForEach(e.steps) { s in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(s.id)").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.55)).frame(width: 20, alignment: .trailing)
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.text)
                    if let d = s.doubt { label(d, "exclamationmark.triangle", warn) }
                    Text((s.from == s.to ? "Zeile \(s.from)" : "Zeile \(s.from)–\(s.to)") + "\n" + s.code)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        switch e.check {
        case .confirmed: label("Zweimal am Skript geprüft. Eine KI kann sich trotzdem irren – es gilt das Skript selbst.", "checkmark.seal", .white.opacity(0.6))
        case .unchecked: label("Die zweite Prüfung hat nicht geklappt. Lies diese Erklärung mit Vorsicht.", "exclamationmark.triangle", warn)
        case .disputed: EmptyView()
        }
    }

    private var findings: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Heikle Stichwörter im Skript").foregroundStyle(.white.opacity(0.6))
            ForEach(explainer.findings, id: \.self) { Text("• " + $0) }
        }
        .font(.system(size: 12))
    }

    private func label(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 12)).foregroundStyle(color)
    }
}
