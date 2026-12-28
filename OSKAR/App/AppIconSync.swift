import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// App-Icon in der Farbe der Persona „Beim Start“ (nicht der, die gerade spricht – sonst wechselte es mitten im Gespräch).
/// Mac: Das Dock-Icon wird in genau dieser Farbe gezeichnet, solange OSKAR läuft; danach zeigt das Dock das mitgelieferte
/// blaue Icon (das Programmpaket selbst zu ändern, würde die Signatur beschädigen).
/// iPhone/iPad: nur mitgelieferte Icons möglich → das farblich nächste; iOS meldet jeden Wechsel mit einem Hinweis.
@MainActor
enum AppIconSync {
    private static var pending: Task<Void, Never>?

    /// Nach jeder Änderung aufrufen. Wartet kurz, damit das Ziehen in der Farbauswahl nicht ständig neue Icons auslöst.
    nonisolated static func refresh() {
        Task { @MainActor in
            pending?.cancel()
            pending = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                await apply(Personas.start.color)
            }
        }
    }

    #if os(macOS)
    private static var shown = Persona.RGB.oskar

    private static func apply(_ color: Persona.RGB) async {
        guard color != shown else { return }
        guard color != .oskar else {
            NSApplication.shared.applicationIconImage = nil // zurück zum mitgelieferten Icon
            shown = color
            return
        }
        let image = await Task.detached(priority: .utility) {
            AppIconArt.render(size: 512, macStyle: true, tint: .init(r: color.r, g: color.g, b: color.b))
        }.value
        guard !Task.isCancelled else { return }
        NSApplication.shared.applicationIconImage = NSImage(cgImage: image, size: NSSize(width: 512, height: 512))
        shown = color
    }
    #else
    /// Farbname aus `Persona.RGB.presets` → Icon im Asset-Katalog (siehe Tools/render-app-icon.swift). Blau = Haupt-Icon.
    private static let alternates = [
        "Türkis": "AppIcon-Tuerkis", "Grün": "AppIcon-Gruen", "Gold": "AppIcon-Gold", "Orange": "AppIcon-Orange",
        "Rot": "AppIcon-Rot", "Rosa": "AppIcon-Rosa", "Violett": "AppIcon-Violett", "Weiß": "AppIcon-Weiss",
    ]

    private static func apply(_ color: Persona.RGB) async {
        let app = UIApplication.shared
        // Im Hintergrund lehnt iOS den Wechsel ab – didBecomeActive holt ihn nach
        guard app.supportsAlternateIcons, app.applicationState == .active else { return }
        let name = alternates[color.nearestPreset]
        guard name != app.alternateIconName else { return }
        do { try await app.setAlternateIconName(name) } catch {
            #if DEBUG
            fputs("APP-ICON \(name ?? "Standard"): \(error.localizedDescription)\n", stderr)
            #endif
        }
    }
    #endif
}

extension Persona.RGB {
    /// Name der ähnlichsten Farbe aus `presets`.
    var nearestPreset: String {
        func distance(_ o: Self) -> Double { pow(r - o.r, 2) + pow(g - o.g, 2) + pow(b - o.b, 2) }
        return Self.presets.min { distance($0.rgb) < distance($1.rgb) }!.name
    }
}
