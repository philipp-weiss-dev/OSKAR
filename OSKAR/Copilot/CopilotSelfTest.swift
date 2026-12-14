#if DEBUG && os(macOS)
import AppKit
import Foundation

/// Selbsttest (nur Debug, Umgebungsvariable `OSKAR_COPILOT_TEST`): Blick auf ein erzeugtes Aufgabenblatt mit Fehler
/// und lokales Auge auf dem Bildschirm. Spricht nichts, schreibt nur ins Protokoll.
enum CopilotSelfTest {
    static func run() {
        Task { @MainActor in
            // 0) Welche Modelle bietet die KI-Toolbox an?
            if let models = try? await KitToolboxAgent.availableModels(baseURL: Prefs.kitBaseURL, key: Keychain.get("kitToolboxKey")) {
                print("[OSKAR.Copilot] KIT-Modelle: \(models.joined(separator: ", "))")
            } else { print("[OSKAR.Copilot] KIT-Modelle: nicht abrufbar (Schlüssel lesbar: \(!Keychain.get("kitToolboxKey").isEmpty))") }
            if ProcessInfo.processInfo.environment["OSKAR_COPILOT_TEST"] == "models" { print("[OSKAR.Copilot] fertig"); return }
            if ProcessInfo.processInfo.environment["OSKAR_COPILOT_TEST"] == "camera" {
                let eye = SceneEye(isScreen: false)
                let cams = CopilotCamera.devices()
                print("[OSKAR.Copilot] Kameras: \(cams.map { $0.localizedName + (CopilotCamera.isDeskView($0) ? " (Desk View)" : "") })")
                guard let cam = cams.first else { print("[OSKAR.Copilot] fertig"); return }
                let source = CopilotCamera(deviceID: cam.uniqueID)
                source.onFrame = { eye.feed($0) }
                do { try await source.start() } catch { print("[OSKAR.Copilot] Kamera: \(error.localizedDescription)"); print("[OSKAR.Copilot] fertig"); return }
                for n in 0..<10 {
                    try? await Task.sleep(for: .seconds(1))
                    let s = eye.snapshot
                    print(String(format: "[OSKAR.Copilot] Kamera %d: Bild=%@ Bewegung=%.3f Veränderung=%.3f aktiv vor %.1f s, Person vor %.1f s, Hände vor %.1f s", n,
                                 s.frame.map { "\($0.width)×\($0.height)" } ?? "–", s.motion, s.change, min(999, Date().timeIntervalSince(s.activeAt)),
                                 min(999, Date().timeIntervalSince(s.personAt)), min(999, Date().timeIntervalSince(s.handsAt))))
                }
                source.stop()
                print("[OSKAR.Copilot] fertig"); return
            }
            // 1) Aufgabenblatt mit Rechenfehler (14 − 6 = 20)
            let sheet = render(lines: ["Aufgabe 3b)  Löse nach x auf:", "", "2x + 6 = 14     | −6", "2x = 20          | :2", "x = 10"])
            guard let b64 = SceneEye.upload(sheet, crisp: true, blurFaces: true) else { print("[OSKAR.Copilot] Bild fehlgeschlagen"); return }
            for strong in [false, true] {
                let c = CopilotBrain.Context(profile: .homework, goal: "Mathe, Gleichungen", isScreen: false, steps: [], stepIndex: 0,
                                             observations: [], hints: [], minutes: 3, reason: "Aktivität hat aufgehört – Schritt vermutlich fertig",
                                             question: nil, verifying: nil)
                let t0 = Date()
                do {
                    let (v, i, o) = try await CopilotBrain.look(c, imageBase64: b64, strong: strong)
                    print(String(format: "[OSKAR.Copilot] %@ %.1f s, %d/%d Token: issue=%@ (%.2f) wo=%@ | say=%@ | stufe=%d next=%d | %@",
                                 strong ? "stark" : "schnell", Date().timeIntervalSince(t0), i, o, v.issue_kind, v.issue_confidence,
                                 v.issue_where, v.say, v.hint_level, v.next_check_s, v.observation))
                } catch { print("[OSKAR.Copilot] Fehler: \(error.localizedDescription)") }
            }
            // 2) Lokales Auge auf dem Bildschirm, 8 s
            let eye = SceneEye(isScreen: true)
            let screen = CopilotScreen(windowID: nil)
            screen.onFrame = { eye.feed($0) }
            do { try await screen.start() } catch { print("[OSKAR.Copilot] Bildschirm: \(error.localizedDescription)"); return }
            for n in 0..<8 {
                try? await Task.sleep(for: .seconds(1))
                let s = eye.snapshot
                print(String(format: "[OSKAR.Copilot] Auge %d: Bild=%@ Bewegung=%.3f Veränderung=%.3f aktiv vor %.1f s", n,
                             s.frame.map { "\($0.width)×\($0.height)" } ?? "–", s.motion, s.change, Date().timeIntervalSince(s.activeAt)))
            }
            screen.stop()
            print("[OSKAR.Copilot] fertig")
        }
    }

    static func render(lines: [String]) -> CGImage {
        let size = NSSize(width: 1200, height: 800)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor(white: 0.97, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        let font = NSFont(name: "Bradley Hand", size: 54) ?? NSFont.systemFont(ofSize: 54)
        for (i, l) in lines.enumerated() {
            (l as NSString).draw(at: NSPoint(x: 80, y: size.height - 140 - CGFloat(i) * 110),
                                 withAttributes: [.font: font, .foregroundColor: NSColor(red: 0.1, green: 0.15, blue: 0.5, alpha: 1)])
        }
        img.unlockFocus()
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
}
#endif
