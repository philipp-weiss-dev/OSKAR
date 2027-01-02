#if os(macOS)
import AppKit
import Photos

/// Werkzeuge `photos` (Fotomediathek) und `video` (Schnitt). Jeder Auftrag soll mit einem einzigen Aufruf fertig werden.
@MainActor
enum MediaTools {
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    static let photosDescription = "Fotomediathek des Nutzers (App „Fotos“, auch iCloud): 'list' zeigt die neuesten Aufnahmen mit Datum und id, 'export' legt sie als Dateien in einen Ordner, 'albums' nennt die Alben. "
        + "IMMER hiermit, nie über AppleScript, die Fotos-App oder den Finder. Ändert und löscht nichts in der Mediathek. Soll ein Video daraus werden, nimm gleich video – vorher exportieren ist unnötig."

    static let videoDescription = "Schneidet Fotos und Videos zu einem fertigen Film (mp4) und öffnet ihn – in EINEM Aufruf, auch direkt aus der Fotomediathek. Das ist DAS Schnittwerkzeug: Ja, du kannst Videos schneiden. "
        + "Kürzen, aneinanderhängen, Diashow, Übergänge (auch Stern, Herz, Glitch …), Bildeffekte, Zeitlupe und Zeitraffer, Text, Titel, Musik, Hoch- und Querformat. Nie ffmpeg, iMovie, Shell oder ein Werk dafür. "
        + "Fehlt ein Übergang oder Effekt, bau ihn mit video_effect und schneide danach damit. "
        + "Aufnahmen entweder aus der Mediathek wählen (count, kind, album, from, to) ODER einzeln in clips nennen. "
        + "Beispiel „die letzten fünf Fotos hintereinander, je ein bis zwei Sekunden“: {\"count\":5,\"kind\":\"photo\",\"seconds\":1.5}. "
        + "Beispiel „schneid aus urlaub.mov Sekunde 10 bis 20 heraus“: {\"clips\":[{\"source\":\"downloads/urlaub.mov\",\"start\":10,\"end\":20}]}. Das Original bleibt unverändert."

    // MARK: photos

    static func photos(_ input: JSON) async throws -> String {
        switch input["action"]?.string ?? "list" {
        case "albums":
            return "Alben: " + (try await PhotoLibrary.albums()).joined(separator: ", ")
        case "export":
            let found = try await chosen(input, standard: 10)
            let folder = try target(input)
            var saved: [URL] = [], failed: [String] = []
            for (i, a) in found.enumerated() {
                try Task.checkCancellation()
                ToolBox.progress?("Hole Aufnahme \(i + 1) von \(found.count) …")
                do {
                    let url = try await PhotoLibrary.save(a, to: folder)
                    saved.append(input["format"]?.string?.lowercased().hasPrefix("j") == true ? try jpeg(url) : url)
                } catch let e as CancellationError { throw e } catch { failed.append(error.localizedDescription) }
            }
            guard !saved.isEmpty else { throw Problem(failed.joined(separator: "; ")) }
            return "Exportiert: \(saved.count) Aufnahme(n) nach \(short(folder)): " + saved.map(\.lastPathComponent).joined(separator: ", ")
                + (failed.isEmpty ? "" : "\nNicht geklappt: " + failed.joined(separator: "; ")) + "\nNicht nachprüfen."
        case "list":
            let found = try await chosen(input, standard: 20)
            return "\(found.count) Aufnahme(n), älteste zuerst:\n" + found.map(line).joined(separator: "\n")
        default: throw Problem("Unbekannte Aktion. Erlaubt: list, export, albums.")
        }
    }

    private static func line(_ a: PHAsset) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "EE d.M.yyyy HH:mm"
        let what = a.mediaType == .video ? "Video, \(Int(a.duration.rounded())) s" : a.mediaSubtypes.contains(.photoScreenshot) ? "Bildschirmfoto" : "Foto"
        return "- \(PhotoLibrary.name(a)) · \(what) · \(a.creationDate.map(f.string) ?? "ohne Datum")\(a.isFavorite ? " · Favorit" : "") · id \(a.localIdentifier.prefix(36))"
    }

    private static func query(_ input: JSON, standard: Int) throws -> PhotoLibrary.Query {
        var q = PhotoLibrary.Query()
        q.count = min(max(input["count"]?.int ?? Int(input["count"]?.string ?? "") ?? standard, 1), 500)
        switch (input["kind"]?.string ?? "").lowercased() {
        case "photo", "photos", "foto", "fotos", "image", "bild", "bilder": q.kind = .photo
        case "video", "videos", "movie": q.kind = .video
        default: q.kind = .all
        }
        q.album = input["album"]?.string
        q.from = try ToolBox.optionalDate(input["from"])
        q.to = try ToolBox.optionalDate(input["to"])
        // „bis 31.12.“ meint den ganzen Tag
        if let d = q.to, (input["to"]?.string ?? "").count <= 10 { q.to = d.addingTimeInterval(86_399) }
        q.favorites = input["favorites"]?.bool == true
        return q
    }

    private static func chosen(_ input: JSON, standard: Int) async throws -> [PHAsset] {
        if let ids = input["ids"]?.array?.compactMap(\.string), !ids.isEmpty {
            var found: [PHAsset] = []
            for id in ids { if let a = try await PhotoLibrary.asset(id: id) { found.append(a) } }
            guard !found.isEmpty else { throw Problem("Keine Aufnahme mit diesen ids. Nimm sie aus photos list.") }
            return found
        }
        // Ein Zeitraum oder Album meint alles darin, nicht nur die letzten paar
        let open = input["count"] == nil && ["from", "to", "album"].contains { !(input[$0]?.string ?? "").isEmpty }
        let found = try await PhotoLibrary.find(try query(input, standard: open ? 200 : standard))
        guard !found.isEmpty else { throw Problem("In der Fotomediathek passt nichts zu dieser Auswahl. Prüf Zeitraum, Album und kind.") }
        return found
    }

    private static func jpeg(_ url: URL) throws -> URL {
        guard !["jpg", "jpeg"].contains(url.pathExtension.lowercased()), VideoMaker.imageTypes.contains(url.pathExtension.lowercased()),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return url }
        let out = try MacFiles.free(url.deletingPathExtension().lastPathComponent + ".jpg", in: url.deletingLastPathComponent())
        guard let dst = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return url }
        CGImageDestinationAddImageFromSource(dst, src, 0, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return url }
        try? FileManager.default.removeItem(at: url) // die eben selbst angelegte Zwischendatei
        return out
    }

    // MARK: video

    static func video(_ input: JSON) async throws -> String {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-film-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        // Eingaben prüfen, bevor etwas geladen wird
        let given = input["clips"]?.array ?? []
        let folder = try target(input)
        let music = try input["music"]?.string.flatMap { $0.isEmpty ? nil : $0 }.map { try MacFiles.existing($0) }
        let looks = try look(input["effect"]?.string), blend = try transition(input["transition"]?.string ?? "")
        var clips: [VideoMaker.Clip] = [], failed: [String] = []

        if given.isEmpty {
            guard ["count", "album", "from", "to", "kind", "favorites"].contains(where: { input[$0] != nil && input[$0] != .null }) else {
                throw Problem("Welche Aufnahmen? Gib count (die letzten N aus der Fotomediathek) oder clips mit Dateien an.")
            }
            let found = try await chosen(input, standard: 10)
            for (i, a) in found.enumerated() {
                try Task.checkCancellation()
                ToolBox.progress?("Hole Aufnahme \(i + 1) von \(found.count) …")
                do { clips.append(.init(url: try await PhotoLibrary.save(a, to: work))) } catch let e as CancellationError { throw e } catch { failed.append(error.localizedDescription) }
            }
        } else {
            for (i, c) in given.enumerated() {
                try Task.checkCancellation()
                // Manche Modelle schicken nur den Pfad statt eines Objekts
                guard let source = (c.string ?? c["source"]?.string ?? c["path"]?.string ?? c["id"]?.string)?.trimmingCharacters(in: .whitespaces), !source.isEmpty else {
                    failed.append("Clip \(i + 1) ohne source"); continue
                }
                func number(_ k: String) -> Double? { c[k]?.double ?? c[k]?.string.flatMap(seconds) }
                let looks = try look(c["effect"]?.string), blend = try c["transition"]?.string.map(transition)
                do {
                    for url in try await files(source, work: work) {
                        clips.append(.init(url: url, start: number("start"), end: number("end"), seconds: number("seconds"), speed: number("speed") ?? 1,
                                           text: c["text"]?.string, effect: looks.effect, look: looks.look, transition: blend))
                    }
                } catch let e as CancellationError { throw e } catch { failed.append("\(source): \(error.localizedDescription)") }
            }
        }
        guard !clips.isEmpty else { throw Problem("Keine Aufnahme verwendbar. " + failed.joined(separator: "; ")) }
        guard clips.count <= 500 else { throw Problem("Das sind \(clips.count) Aufnahmen, höchstens 500 gehen in einen Film.") }

        var maker = VideoMaker(clips: clips)
        maker.seconds = input["seconds"]?.double ?? input["seconds"]?.string.flatMap(seconds)
        // Aus der Mediathek gemischt: ohne Angabe nicht minutenlange Videos zwischen Fotos setzen
        if maker.seconds == nil, given.isEmpty, clips.contains(where: { VideoMaker.imageTypes.contains($0.url.pathExtension.lowercased()) }) { maker.seconds = 1.5 }
        maker.transition = blend
        maker.transitionSeconds = input["transition_seconds"]?.double ?? input["transition_seconds"]?.string.flatMap(seconds)
        maker.effect = looks.effect ?? .none; maker.look = looks.look
        maker.shape = VideoMaker.Shape(rawValue: input["format"]?.string?.lowercased() ?? "") ?? .auto
        maker.zoom = input["zoom"]?.bool == true
        maker.title = input["title"]?.string
        maker.music = music
        maker.sound = input["sound"]?.bool
        maker.uhd = input["uhd"]?.bool == true

        let film = work.appendingPathComponent("film.mp4")
        ToolBox.progress?("Schneide den Film …")
        let show = ToolBox.progress
        let m = maker
        let job = Task.detached(priority: .userInitiated) {
            try await m.render(to: film) { part in Task { @MainActor in show?("Schneide den Film … \(Int(part * 100)) %") } }
        }
        let done = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }

        var name = (input["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        if VideoMaker.movieTypes.contains((name as NSString).pathExtension.lowercased()) { name = (name as NSString).deletingPathExtension }
        if name.isEmpty {
            let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.dateFormat = "d. MMMM yyyy"
            name = "Film vom \(f.string(from: Date()))"
        }
        let url = try MacFiles.free(name + ".mp4", in: folder)
        try FileManager.default.moveItem(at: film, to: url)
        failed += done.skipped

        var extra = ""
        if input["to_photos"]?.bool == true {
            do { try await PhotoLibrary.add(video: url); extra += ", auch in der Fotomediathek" } catch { failed.append("In Fotos ablegen: \(error.localizedDescription)") }
        }
        if input["open"]?.bool != false, mayOpen { NSWorkspace.shared.open(url); extra += ", für den Nutzer geöffnet" }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return "Erstellt und geprüft: \(short(url)) – \(done.used) Aufnahme(n), \(String(format: "%.1f", done.seconds)) s, \(Int(done.size.width))×\(Int(done.size.height)), "
            + "\(done.hasSound ? "mit Ton" : "ohne Ton"), \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))\(extra)."
            + (failed.isEmpty ? "" : "\nNicht dabei (dem Nutzer sagen): " + failed.joined(separator: "; "))
            + "\nVerwendet: " + clips.prefix(40).map(\.url.lastPathComponent).joined(separator: ", ")
            + "\nNicht nachprüfen und nicht noch einmal erstellen; sag dem Nutzer kurz, was drin ist und wo der Film liegt."
    }

    #if DEBUG
    private static var mayOpen: Bool { FilesSelfTest.folder == nil }
    private static func target(_ input: JSON) throws -> URL { try FilesSelfTest.folder ?? MacFiles.target(input["folder"]?.string, standard: "downloads") }
    #else
    private static let mayOpen = true
    private static func target(_ input: JSON) throws -> URL { try MacFiles.target(input["folder"]?.string, standard: "downloads") }
    #endif

    /// Quelle eines Clips: id aus der Mediathek, Datei oder ganzer Ordner (dann alles darin nach Namen).
    private static func files(_ source: String, work: URL) async throws -> [URL] {
        if source.range(of: #"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(/.*)?$"#, options: .regularExpression) != nil {
            guard let a = try await PhotoLibrary.asset(id: source) else { throw Problem("nicht in der Fotomediathek") }
            return [try await PhotoLibrary.save(a, to: work)]
        }
        let url = try MacFiles.existing(source)
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [url] }
        let all = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { VideoMaker.imageTypes.union(VideoMaker.movieTypes).contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !all.isEmpty else { throw Problem("keine Fotos oder Videos in diesem Ordner") }
        return all
    }

    /// „12.5“, „1:30“ oder „0:01:30“ → Sekunden.
    nonisolated static func seconds(_ s: String) -> Double? {
        let parts = s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, !parts.contains(nil) else { return nil }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    /// Unbekannte Namen nie still übergehen – sonst meldet OSKAR einen Effekt, der nicht im Film ist.
    private static func transition(_ name: String) throws -> VideoMaker.Transition {
        switch VideoEffect.key(name) {
        case "", "none", "cut", "keine", "keiner", "hart": return .none
        case "crossfade", "fade", "dissolve", "ueberblendung", "uberblendung": return .crossfade
        case "black", "schwarz", "schwarzblende": return .black
        default:
            if let e = VideoEffect.find(name, .transition) { return .custom(e) }
            throw Problem("Den Übergang „\(name)“ gibt es noch nicht. Bau ihn jetzt mit video_effect (kind transition, name \"\(name)\") und ruf danach video noch einmal auf – oder nimm einen vorhandenen: \(VideoEffect.catalog(.transition)).")
        }
    }
    private static func look(_ name: String?) throws -> (effect: VideoMaker.Effect?, look: VideoEffect?) {
        guard let name, !name.isEmpty else { return (nil, nil) }
        if let e = VideoMaker.Effect(rawValue: name.lowercased()) { return (e, nil) }
        if let l = VideoEffect.find(name, .look) { return (nil, l) }
        throw Problem("Den Effekt „\(name)“ gibt es noch nicht. Bau ihn jetzt mit video_effect (kind look, name \"\(name)\") und ruf danach video noch einmal auf – oder nimm einen vorhandenen: \(VideoEffect.catalog(.look)).")
    }

    static func effect(_ input: JSON) async throws -> String {
        let name = input["name"]?.string ?? "", kind = VideoEffect.Kind(rawValue: input["kind"]?.string?.lowercased() ?? "") ?? .transition
        switch input["action"]?.string ?? "make" {
        case "list": return "Übergänge: none, crossfade, black, \(VideoEffect.catalog(.transition))\nEffekte: bw, sepia, warm, cold, vintage, vivid, \(VideoEffect.catalog(.look))"
        case "delete": return try VideoEffect.delete(name)
        case "read":
            guard let e = VideoEffect.find(name, .transition) ?? VideoEffect.find(name, .look) else { throw Problem("Keinen Effekt „\(name)“ gefunden.") }
            return e.code
        default:
            let about = input["about"]?.string ?? name, code = input["code"]?.string ?? ""
            return try await Task.detached { try VideoEffect.make(name: name, kind: kind, about: about, code: code) }.value
        }
    }
    private static func short(_ url: URL) -> String { url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }

    // MARK: Irrwege

    /// AppleScript und Shell führten bei Fotos und Videos in Sackgassen – deshalb gleich auf die Werkzeuge verweisen.
    static func hint(for script: String) -> String? {
        let s = script.lowercased()
        if s.contains("node_modules") || s.contains("dyld_library_path") {
            return "Programme aus fremden Projektordnern benutzt OSKAR nicht. Für Videos nimm video, für Fotos photos, sonst Bordmittel."
        }
        if s.range(of: #"(^|[\s;&|("'/])ff(mpeg|probe)\b"#, options: .regularExpression) != nil, !FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffmpeg"),
           !FileManager.default.isExecutableFile(atPath: "/usr/local/bin/ffmpeg") {
            return "ffmpeg ist nicht installiert und nicht nötig. Nimm video: schneidet Fotos und Videos in einem Aufruf, auch direkt aus der Fotomediathek."
        }
        if s.range(of: #"application (id )?\\?"(photos|fotos|com\.apple\.photos)\\?""#, options: .regularExpression) != nil, s.range(of: #"\b(media items?|export)\b"#, options: .regularExpression) != nil {
            return "Nicht über AppleScript: photos listet und exportiert Aufnahmen aus der Mediathek, video schneidet daraus direkt einen Film."
        }
        return nil
    }
}
#endif
