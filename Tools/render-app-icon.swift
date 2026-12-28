import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Schreibt die App-Icons in den Asset-Katalog. Gezeichnet wird in OSKAR/App/AppIconArt.swift.
// Aufruf: Tools/render-app-icon.sh [Asset-Katalog]

@main
enum RenderAppIcon {
    /// iOS kann nur mitgelieferte Icons zeigen: eins je Farbe aus `Persona.RGB.presets` (außer OSKARs Blau).
    /// Namen und Farben müssen zu `AppIconSync.alternates` passen.
    static let alternates: [(name: String, tint: AppIconArt.Tint)] = [
        ("AppIcon-Tuerkis", .init(r: 0.05, g: 0.75, b: 0.8)),
        ("AppIcon-Gruen", .init(r: 0.2, g: 0.85, b: 0.35)),
        ("AppIcon-Gold", .init(r: 1, g: 0.72, b: 0.15)),
        ("AppIcon-Orange", .init(r: 1, g: 0.45, b: 0.12)),
        ("AppIcon-Rot", .init(r: 1, g: 0.2, b: 0.25)),
        ("AppIcon-Rosa", .init(r: 1, g: 0.35, b: 0.7)),
        ("AppIcon-Violett", .init(r: 0.6, g: 0.3, b: 1)),
        ("AppIcon-Weiss", .init(r: 0.85, g: 0.88, b: 0.95)),
    ]

    static func main() throws {
        let catalog = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "OSKAR/Assets.xcassets")
        let main = catalog.appendingPathComponent("AppIcon.appiconset")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        save(AppIconArt.render(size: 1024, macStyle: false), main.appendingPathComponent("AppIcon-iOS-1024.png"))
        save(AppIconArt.render(size: 1024, macStyle: true), main.appendingPathComponent("AppIcon-Mac-1024.png"))
        save(AppIconArt.render(size: 512, macStyle: true), main.appendingPathComponent("AppIcon-Mac-512.png"))

        for a in alternates {
            let set = catalog.appendingPathComponent("\(a.name).appiconset")
            try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
            save(AppIconArt.render(size: 1024, macStyle: false, tint: a.tint), set.appendingPathComponent("\(a.name).png"))
            let json = """
            {
              "images" : [
                { "filename" : "\(a.name).png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
              ],
              "info" : { "author" : "xcode", "version" : 1 }
            }

            """
            try json.write(to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
        }
    }

    static func save(_ img: CGImage, _ url: URL) {
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { fatalError("Schreiben fehlgeschlagen: \(url.path)") }
        print("geschrieben:", url.path)
    }
}
