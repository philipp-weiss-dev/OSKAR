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
            if ProcessInfo.processInfo.environment["OSKAR_COPILOT_TEST"] == "v3" {
                let start = render(lines: ["Rührschüssel, Mehl, Zucker,", "Eier, Butter, Kakao"], font: NSFont.boldSystemFont(ofSize: 70), dark: false)
                let oven = render(lines: ["Kuchen ist gerade", "aus dem Ofen gekommen", "(heiße Form auf dem Rost)"], font: NSFont.boldSystemFont(ofSize: 64), dark: false)
                var steps: [String] = []
                for (img, idx, reason) in [(start, 0, "Erster Blick – verschaff dir einen Überblick"), (oven, -1, "Das Bild hat sich deutlich verändert")] {
                    guard let b64 = SceneEye.upload(img, crisp: false, blurFaces: false) else { continue }
                    let c = CopilotBrain.Context(profile: .baking, goal: "Marmorkuchen", isScreen: false, steps: steps,
                                                 stepIndex: idx < 0 ? max(0, steps.count - 3) : idx, observations: [], hints: [], minutes: idx < 0 ? 70 : 0,
                                                 reason: reason, question: nil, verifying: nil, chattiness: .accompanying, shown: false)
                    do {
                        let (v, _, _) = try await CopilotBrain.look(c, imageBase64: b64, strong: false)
                        if !v.steps.isEmpty { steps = v.steps }
                        print("[OSKAR.Copilot] Schritte: \(steps.enumerated().map { "\($0.offset). \($0.element)" }.joined(separator: " | "))")
                        print("[OSKAR.Copilot] say=\(v.say) | nächster=\(v.next_step) | timer=\(v.timer_minutes) \(v.timer_label) | index=\(v.step_index)")
                    } catch { print("[OSKAR.Copilot] Fehler: \(error.localizedDescription)") }
                }
                print("[OSKAR.Copilot] fertig"); return
            }
            if ProcessInfo.processInfo.environment["OSKAR_COPILOT_TEST"] == "v2" {
                // Anzeige ablesen
                for txt in ["248 g", "250g", "1,25 kg", "37°C"] {
                    let img = render(lines: ["", txt], font: NSFont.monospacedDigitSystemFont(ofSize: 140, weight: .bold), dark: true)
                    let unit = txt.contains("kg") ? "kg" : (txt.contains("°") ? "°C" : "g")
                    print("[OSKAR.Copilot] Anzeige „\(txt)“ → \(SceneEye.readDisplay(img, unit: unit).map { String($0) } ?? "nichts")")
                }
                // Hingehaltene Zutat beim Backen
                let pack = render(lines: ["Weizenmehl", "Type 405", "1 kg"], font: NSFont.boldSystemFont(ofSize: 90), dark: false)
                if let b64 = SceneEye.upload(pack, crisp: false, blurFaces: false) {
                    let c = CopilotBrain.Context(profile: .baking, goal: "Zimtschnecken", isScreen: false,
                                                 steps: ["Hefe in lauwarmer Milch auflösen", "500 g Mehl abwiegen", "Butter und Zucker dazugeben", "Teig kneten"],
                                                 stepIndex: 1, observations: ["Hefe ist in der Milch aufgelöst"], hints: [], minutes: 6,
                                                 reason: CopilotSession.shownReason, question: nil, verifying: nil, chattiness: .commentator, shown: true)
                    let t0 = Date()
                    do {
                        let (v, _, _) = try await CopilotBrain.look(c, imageBase64: b64, strong: false)
                        print(String(format: "[OSKAR.Copilot] Hingehalten %.1f s: say=%@ | nächster=%@ | Wache=%@ %.0f %@ | %@", Date().timeIntervalSince(t0),
                                     v.say, v.next_step, v.watch_label, v.watch_target, v.watch_unit, v.observation))
                    } catch { print("[OSKAR.Copilot] Fehler: \(error.localizedDescription)") }
                }
                print("[OSKAR.Copilot] fertig"); return
            }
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
        render(lines: lines, font: NSFont(name: "Bradley Hand", size: 54) ?? NSFont.systemFont(ofSize: 54), dark: false)
    }

    static func render(lines: [String], font: NSFont, dark: Bool) -> CGImage {
        let size = NSSize(width: 1200, height: 800)
        let img = NSImage(size: size)
        img.lockFocus()
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        for (i, l) in lines.enumerated() {
            (l as NSString).draw(at: NSPoint(x: 80, y: size.height - 140 - CGFloat(i) * font.pointSize * 1.6),
                                 withAttributes: [.font: font, .foregroundColor: dark ? NSColor(red: 0.5, green: 1, blue: 0.6, alpha: 1) : NSColor(red: 0.1, green: 0.15, blue: 0.5, alpha: 1)])
        }
        img.unlockFocus()
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
}
#endif
