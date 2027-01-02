import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Spielt Musik über Spotify.
///
/// Mit Spotify-Login (Premium): Track suchen und die Wiedergabe per Web-API direkt auf diesem Gerät
/// starten – echtes Autoplay. Läuft die Spotify-App noch nicht, wird sie kurz geweckt.
/// Ohne Login: Spotify mit Track-URI bzw. Suche öffnen (Spotify startet dann nicht zuverlässig selbst).
@MainActor
enum SpotifyService {
    struct Track: Sendable {
        let uri: String; let name: String; let artist: String; var album: String? = nil
        /// Playlist oder Album als Ganzes abspielen (statt eines einzelnen Songs)
        var isContext = false
    }

    enum PlayKind: String, Sendable { case track, playlist }

    /// Schritt-für-Schritt-Protokoll (Konsole), um Wiedergabeprobleme auf dem Gerät nachzuvollziehen.
    static func log(_ s: String) { print("[OSKAR.Spotify] \(s)"); fflush(stdout) }

    /// Steht in der Antwort, wenn von mehreren gewünschten Songs einer nicht geklappt hat.
    nonisolated static let problemMark = " Nicht geklappt: "

    /// Mehrere Songs nacheinander: „A; B“ oder „A und danach B“ – der erste startet, die übrigen kommen in die Warteschlange.
    @discardableResult
    static func play(query: String, kind: PlayKind = .track) async -> String {
        log("play(\"\(query)\") – eingeloggt: \(SpotifyAuth.shared.isLoggedIn), Client-ID gesetzt: \(!Keychain.get("spotifyClientId").isEmpty)")
        if SpotifyAuth.shared.isLoggedIn {
            do {
                let r = try await playViaAPI(query, kind: kind)
            MusicVisualizer.shared.songStarted()
            return r
            } catch let problem as PlaylistProblem {
                log(problem.localizedDescription)
                return problem.localizedDescription
            } catch {
                log("Autoplay fehlgeschlagen: \(error.localizedDescription)")
                // Nicht die Spotify-Suche öffnen: Das risse den Nutzer aus OSKAR, ohne dass etwas spielt.
                return "Das konnte ich nicht abspielen: \(error.localizedDescription)"
            }
        }
        return await openOnly(query)
    }

    // MARK: - Steuerung

    /// Pause, Fortsetzen, Weiter, Zurück, Lautstärke – im Hintergrund über die Web-API.
    static func control(_ action: String, volume: Int? = nil) async -> String {
        guard SpotifyAuth.shared.isLoggedIn else { return "Für die Musiksteuerung in den Einstellungen bei Spotify anmelden." }
        do {
            let token = try await SpotifyAuth.shared.token()
            let base = "https://api.spotify.com/v1/me/player"
            var (method, path) = ("PUT", "/pause")
            var query: [URLQueryItem] = []
            switch action.lowercased() {
            case "pause", "stop": break
            case "resume", "play", "continue": path = "/play"
            case "next", "skip": (method, path) = ("POST", "/next")
            case "previous", "back": (method, path) = ("POST", "/previous")
            case "volume":
                guard let v = volume, v >= 0 else { return "Welche Lautstärke?" }
                path = "/volume"; query = [.init(name: "volume_percent", value: String(min(100, v)))]
            default: return "Unbekannte Aktion „\(action)“."
            }
            var c = URLComponents(string: base + path)!
            if !query.isEmpty { c.queryItems = query }
            var res = try await request(c.url!, method: method, token: token, body: path == "/play" ? [:] : nil)
            // Kein aktives Gerät (z. B. Spotify länger pausiert) → dieses Gerät gezielt ansprechen
            if res.status == 404, let device = try await localDevice(token: token) {
                c.queryItems = query + [.init(name: "device_id", value: device)]
                res = try await request(c.url!, method: method, token: token, body: path == "/play" ? [:] : nil)
            }
            log("Steuerung \(action) → \(res.status)")
            guard (200..<300).contains(res.status) else {
                return res.status == 404 ? "Spotify spielt gerade auf keinem Gerät." : "Spotify-Fehler \(res.status)."
            }
            switch path {
            case "/pause": MusicVisualizer.shared.songStopped()
            case "/play", "/next", "/previous": MusicVisualizer.shared.songStarted()
            default: break
            }
            return "Erledigt."
        } catch {
            return "Spotify-Steuerung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    // MARK: - Web-API-Wiedergabe

    private static func playViaAPI(_ query: String, kind: PlayKind = .track) async throws -> String {
        let token = try await SpotifyAuth.shared.token()
        let (tracks, missing) = try await resolveAll(query, kind: kind, token: token)
        guard let track = tracks.first else {
            throw err(kind == .playlist ? "Keine Playlist zu „\(query)“ gefunden." : "Kein Song zu „\(query)“ gefunden.")
        }
        log("Track: \(track.name) – \(track.artist) (\(track.uri))")

        #if os(iOS)
        // Falls OSKAR gleich in den Hintergrund geht (Spotify wird geöffnet), Zeit zum Fertigstellen sichern.
        // Läuft höchstens ~25 s (Polling unten), unter dem System-Limit von ~30 s.
        let bgTask = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        defer { UIApplication.shared.endBackgroundTask(bgTask) }
        #endif

        var device = try await localDevice(token: token)
        log("Gerät vor Start: \(device ?? "keins")")
        var woke = false
        if device == nil {
            // Spotify-App läuft (noch) nicht als Connect-Gerät → im Hintergrund wecken.
            device = try await wake(track, token: token)
            woke = true
        }

        // Beim Wecken startet Spotify den Song bereits selbst (App Remote / Link). Dann NICHT noch einmal
        // „play“ senden – das würde den Song nach einer Sekunde von vorn beginnen lassen.
        var status: Int
        if woke, try await startedByWake(track, token: token) {
            status = 204
        } else {
            status = try await putPlay(track, device: device, token: token, attempts: woke ? 3 : 1)
        }
        if !(200..<300).contains(status) && status != 403 && !woke {
            // Spotify listet das Gerät oft noch, obwohl die App längst beendet ist → jetzt wecken.
            log("Gerät reagiert nicht (veraltet) – Spotify wecken")
            device = try await wake(track, token: token) ?? device
            if try await startedByWake(track, token: token) {
                status = 204
            } else {
                status = try await putPlay(track, device: device, token: token, attempts: 3)
            }
        }
        guard (200..<300).contains(status) else {
            switch status {
            case 403: throw err("Spotify Premium wird für gezielte Wiedergabe benötigt.")
            case 404: throw err("Spotify-App hat sich nicht als Wiedergabegerät gemeldet.")
            default: throw err("Spotify-Fehler \(status).")
            }
        }
        var c = URLComponents(string: "https://api.spotify.com/v1/me/player/play")!
        if let device { c.queryItems = [.init(name: "device_id", value: device)] }
        // Gegenprobe: läuft wirklich etwas? Sonst einmal fortsetzen (z. B. wenn Spotify beim Kaltstart pausiert).
        try await Task.sleep(for: .milliseconds(1500))
        let state = try await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token)
        let playing = (try? JSON.parse(state.data))?["is_playing"]?.bool ?? false
        log("Wiedergabe läuft: \(playing)")
        if !playing {
            let resume = try await request(c.url!, method: "PUT", token: token, body: [:])
            log("Fortsetzen → \(resume.status)")
        }
        // Erst jetzt einreihen: die Warteschlange braucht ein aktives Gerät.
        var queued: [Track] = [], failed = missing
        for next in tracks.dropFirst() {
            // Der erste Song läuft schon – ein Netzfehler hier darf ihn nicht über den Fallback neu starten
            if (try? await enqueue(next, device: device, token: token)) == true { queued.append(next) } else { failed.append(next.name) }
        }
        func label(_ t: Track) -> String { "„\(t.name)“\(t.artist.isEmpty ? "" : " von \(t.artist)")" }
        return "Spiele " + ([track] + queued).map(label).joined(separator: ", danach ") + "."
            + (failed.isEmpty ? "" : Self.problemMark + failed.map { "„\($0)“" }.joined(separator: ", ") + ".")
    }

    /// Song hinter den laufenden in die Warteschlange stellen. Direkt nach dem Start ist das Gerät manchmal noch nicht bereit.
    private static func enqueue(_ track: Track, device: String?, token: String) async throws -> Bool {
        guard !track.isContext else { return false } // Spotify nimmt nur einzelne Songs in die Warteschlange
        var c = URLComponents(string: "https://api.spotify.com/v1/me/player/queue")!
        c.queryItems = [.init(name: "uri", value: track.uri)] + (device.map { [.init(name: "device_id", value: $0)] } ?? [])
        for attempt in 0..<3 {
            let status = try await request(c.url!, method: "POST", token: token).status
            log("Warteschlange: \(track.name) (Versuch \(attempt + 1)) → \(status)")
            if (200..<300).contains(status) { return true }
            // Nur bei „kein Gerät“ und Überlastung wiederholen – sonst stünde der Song womöglich doppelt drin
            guard status == 404 || status == 429 else { return false }
            if attempt < 2 { try await Task.sleep(for: .seconds(Double(attempt + 1))) }
        }
        return false
    }

    /// Alle gewünschten Songs in Reihenfolge; `missing` sind die Wünsche ohne Treffer.
    private static func resolveAll(_ query: String, kind: PlayKind, token: String) async throws -> (tracks: [Track], missing: [String]) {
        guard kind == .track, spotifyURI(from: query) == nil || query.contains(";") else {
            return (try await resolve(query, kind: kind, token: token).map { [$0] } ?? [], [])
        }
        var tracks: [Track] = [], missing: [String] = []
        for part in SongList.split(query) {
            if spotifyURI(from: part) == nil, let wish = PlaylistWish.parse(part) {
                tracks.append(try await playlist(wish, token: token))
            } else if let name = ArtistWish.parse(part) {
                if let t = try await artist(name, token: token) { tracks.append(t) }
                else if let t = try await search(name, token: token) { tracks.append(t) }
                else { missing.append(name) }
            } else if spotifyURI(from: part) == nil, let several = try await severalSongs(part, token: token) {
                tracks += several
            } else if let t = try await resolve(part, kind: kind, token: token) {
                tracks.append(t)
            } else {
                missing.append(part)
            }
        }
        return (tracks, missing)
    }

    /// „pokerface und perfect“ sind zwei Songs, „Marmor, Stein und Eisen bricht“ ist einer. Getrennt wird nur, wenn kein
    /// Treffer den ganzen Text abdeckt, die einzelnen Teile aber alle einen passenden Song haben. Sonst `nil`.
    private static func severalSongs(_ text: String, token: String) async throws -> [Track]? {
        let parts = SongList.splitLoosely(text)
        guard parts.count > 1 else { return nil }
        if try await candidates(text, token: token).contains(where: { covers($0, text) }) { return nil }
        var found: [Track] = []
        for p in parts {
            guard let t = try await search(p, token: token), covers(t, p) else { return nil }
            found.append(t)
        }
        return found
    }

    /// Kommen alle Suchwörter in Titel oder Interpret vor? Ohne Leerzeichen verglichen, damit „pokerface“ zu „Poker Face“ passt.
    private static func covers(_ t: Track, _ query: String) -> Bool {
        let all = (t.name + t.artist).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
        return words(query).subtracting(["und", "and", "von", "by"]).allSatisfy { all.contains($0) }
    }

    /// Spotify-Link oder -URI („open.spotify.com/playlist/…“, „spotify:track:…“) in eine URI umwandeln.
    static func spotifyURI(from s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("spotify:"), t.split(separator: ":").count >= 3 { return t }
        guard let r = t.range(of: #"open\.spotify\.com/(?:intl-[a-z]+/)?(track|playlist|album)/([A-Za-z0-9]+)"#, options: .regularExpression) else { return nil }
        let parts = t[r].split(separator: "/")
        return "spotify:\(parts[parts.count - 2]):\(parts[parts.count - 1])"
    }

    /// Was soll gespielt werden? Link → genau das; Playlist → eigene, dann öffentliche Playlists; sonst Songsuche.
    private static func resolve(_ query: String, kind: PlayKind, token: String) async throws -> Track? {
        if let uri = spotifyURI(from: query) {
            let p = uri.split(separator: ":"); let type = String(p[1]), id = String(p[2])
            if type == "track" {
                let (data, _) = try await request(URL(string: "https://api.spotify.com/v1/tracks/\(id)")!, token: token)
                let j = try JSON.parse(data)
                return Track(uri: uri, name: j["name"]?.string ?? "Song",
                             artist: (j["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: ", "),
                             album: j["album"]?["uri"]?.string)
            }
            let (data, _) = try await request(URL(string: "https://api.spotify.com/v1/\(type)s/\(id)")!, token: token)
            let j = try? JSON.parse(data)
            return Track(uri: uri, name: j?["name"]?.string ?? (type == "album" ? "Album" : "Playlist"),
                         artist: j?["owner"]?["display_name"]?.string ?? (j?["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: ", "),
                         isContext: true)
        }
        if kind == .playlist {
            // Eigene zuerst: „Playlist-Name“ in den Einstellungen meint meist die eigene
            let wish = PlaylistWish.parse(query) ?? PlaylistWish(name: query, full: query)
            if let own = try? await ownPlaylist(wish, token: token) { return own }
            return try await publicPlaylist(query, token: token)
        }
        return try await search(query, token: token)
    }

    /// Künstler als Ganzes abspielen („was von Pink“). `nil`, wenn keiner so heißt.
    private static func artist(_ name: String, token: String) async throws -> Track? {
        var c = URLComponents(string: "https://api.spotify.com/v1/search")!
        c.queryItems = [.init(name: "q", value: name), .init(name: "type", value: "artist"), .init(name: "limit", value: "10"),
                        .init(name: "market", value: Locale.current.region?.identifier ?? "DE")]
        let (data, _) = try await request(c.url!, token: token)
        let found = (try JSON.parse(data)["artists"]?["items"]?.array ?? []).compactMap { item -> Track? in
            guard let uri = item["uri"]?.string, let title = item["name"]?.string else { return nil }
            return Track(uri: uri, name: title, artist: "", isContext: true)
        }
        // Spotify sortiert nach Bekanntheit: der erste gleichnamige gewinnt, sonst der erste, der den Namen enthält
        let wanted = ArtistWish.key(name)
        guard !wanted.isEmpty else { return nil }
        let best = found.first { ArtistWish.key($0.name) == wanted } ?? found.first { ArtistWish.key($0.name).contains(wanted) }
        log("Künstler „\(name)“ → \(best?.name ?? "keiner") (aus \(found.map(\.name).joined(separator: ", ")))")
        return best
    }

    /// Klare Meldung statt Spotify-Suche, wenn eine gewünschte Playlist nicht zu finden ist.
    private struct PlaylistProblem: LocalizedError { let errorDescription: String? }

    /// Gesagter oder getippter Playlist-Wunsch: eigene und gefolgte Playlists zuerst, sonst die öffentliche Suche.
    private static func playlist(_ wish: PlaylistWish, token: String) async throws -> Track {
        if let own = try await ownPlaylist(wish, token: token) { return own }
        // Ohne Rechte nicht einfach eine fremde Playlist gleichen Namens starten
        guard SpotifyAuth.shared.canReadPlaylists else {
            throw PlaylistProblem(errorDescription: "Deine Playlists darf ich noch nicht sehen. Melde dich in den Einstellungen einmal von Spotify ab und wieder an.")
        }
        if wish.bare { throw PlaylistProblem(errorDescription: "Welche Playlist meinst du?") }
        if !wish.mine, let found = try await publicPlaylist(wish.name, token: token) { return found }
        throw PlaylistProblem(errorDescription: "Keine Playlist „\(wish.name)“ gefunden.")
    }

    /// In den eigenen und gefolgten Playlists suchen. `nil`, wenn keine passt oder die Rechte fehlen.
    private static func ownPlaylist(_ wish: PlaylistWish, token: String) async throws -> Track? {
        guard SpotifyAuth.shared.canReadPlaylists else { log("Eigene Playlists: Rechte fehlen, neu anmelden"); return nil }
        var all: [Track] = []
        var next = URL(string: "https://api.spotify.com/v1/me/playlists?limit=50")
        while let url = next, all.count < 1000 {
            let (data, status) = try await request(url, token: token)
            guard status == 200 else { throw err("Playlists nicht lesbar (Spotify-Fehler \(status)).") }
            let j = try JSON.parse(data)
            all += playlists(j["items"])
            next = j["next"]?.string.flatMap { URL(string: $0) }
        }
        guard let i = wish.bestIndex(in: all.map(\.name)) else {
            log("Eigene Playlists: „\(wish.name)“ nicht unter \(all.count)")
            return nil
        }
        log("Eigene Playlist „\(wish.name)“ → \(all[i].name) (\(all[i].uri))")
        return all[i]
    }

    private static func publicPlaylist(_ query: String, token: String) async throws -> Track? {
        var c = URLComponents(string: "https://api.spotify.com/v1/search")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "type", value: "playlist"), .init(name: "limit", value: "10"),
                        .init(name: "market", value: Locale.current.region?.identifier ?? "DE")]
        let (data, _) = try await request(c.url!, token: token)
        let items = playlists(try JSON.parse(data)["playlists"]?["items"])
        let wanted = words(query)
        let best = items.max { words($0.name).intersection(wanted).count < words($1.name).intersection(wanted).count } ?? items.first
        if let best { log("Playlist „\(query)“ → \(best.name) (\(best.uri))") }
        return best
    }

    /// Spotify liefert hier teils null-Einträge.
    private static func playlists(_ items: JSON?) -> [Track] {
        (items?.array ?? []).compactMap { item in
            guard let uri = item["uri"]?.string else { return nil }
            return Track(uri: uri, name: item["name"]?.string ?? "Playlist",
                         artist: item["owner"]?["display_name"]?.string ?? "", isContext: true)
        }
    }

    /// Spotify-App wecken, ohne dass der Nutzer OSKAR verlassen muss, und auf das Gerät warten.
    private static func wake(_ track: Track, token: String) async throws -> String? {
        #if os(iOS)
        // Gesperrt / im Hintergrund lässt iOS keine andere App öffnen – nicht vergeblich warten.
        if UIApplication.shared.applicationState != .active {
            log("Im Hintergrund – Spotify kann erst nach dem Entsperren geweckt werden")
            return nil
        }
        #endif
        #if os(macOS)
        // Mac: Spotify unsichtbar im Hintergrund starten – OSKAR bleibt vorne.
        await launchHidden()
        #elseif canImport(SpotifyiOS)
        // iOS erlaubt keinen unsichtbaren Start fremder Apps. Über das Spotify-SDK kommt Spotify
        // nur kurz nach vorn, startet den Song selbst und springt sofort zu OSKAR zurück.
        if await SpotifyRemote.shared.wakeAndPlay(track.uri) {
            log("Spotify per App Remote geweckt")
        } else {
            openURL(track.uri)
        }
        #else
        openURL(track.uri)
        #endif
        // Warten, bis der Song läuft oder sich das Gerät meldet (Kaltstart: 2–15 s)
        var device: String?
        for i in 0..<40 {
            try await Task.sleep(for: .milliseconds(500))
            if i % 2 == 1, try await isPlaying(track, token: token, quiet: true) { break }
            device = try await localDevice(token: token)
            if device != nil, i >= 3 { break }
        }
        log("Gerät nach Wecken: \(device ?? "keins")")
        return device
    }


    /// Was läuft gerade? (für den Stimmungs-Visualizer)
    static func playbackState() async -> (playing: Bool, uri: String?, name: String, artist: String, progress: Double?, duration: Double?)? {
        guard SpotifyAuth.shared.isLoggedIn, let token = try? await SpotifyAuth.shared.token(),
              let s = try? await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token) else { return nil }
        if s.status == 204 { return (false, nil, "", "", nil, nil) }
        guard let j = try? JSON.parse(s.data) else { return nil }
        let item = j["item"]
        return (j["is_playing"]?.bool ?? false, item?["uri"]?.string, item?["name"]?.string ?? "",
                (item?["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: ", "),
                j["progress_ms"]?.double.map { $0 / 1000 }, item?["duration_ms"]?.double.map { $0 / 1000 })
    }

    // MARK: - Geschmack

    /// Favoriten, zuletzt Gehörtes und Playlist-Namen als Text für `TasteProfile`. `nil` ohne Anmeldung oder Daten.
    /// Genres liefert Spotify nicht verlässlich – die Stilrichtung erkennt das Modell an den Namen.
    static func tasteData() async -> String? {
        guard SpotifyAuth.shared.isLoggedIn, let token = try? await SpotifyAuth.shared.token() else { return nil }
        func items(_ path: String) async -> [JSON] {
            guard let r = try? await request(URL(string: "https://api.spotify.com/v1/me/" + path)!, token: token) else { return [] }
            guard r.status == 200 else { log("Geschmack: \(path.prefix { $0 != "?" }) → \(r.status)"); return [] }
            return (try? JSON.parse(r.data))?["items"]?.array ?? []
        }
        func song(_ t: JSON?) -> String? {
            guard let name = t?["name"]?.string else { return nil }
            return name + " – " + (t?["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: ", ")
        }
        var lines: [String] = []
        func add(_ title: String, _ names: [String]) { if !names.isEmpty { lines.append(title + ": " + names.joined(separator: "; ") + ".") } }
        if SpotifyAuth.shared.canReadTaste {
            add("Lieblingskünstler seit etwa einem Jahr", await items("top/artists?time_range=long_term&limit=20").compactMap { $0["name"]?.string })
            add("Lieblingskünstler der letzten vier Wochen", await items("top/artists?time_range=short_term&limit=15").compactMap { $0["name"]?.string })
            add("Lieblingssongs des letzten halben Jahres", await items("top/tracks?time_range=medium_term&limit=25").compactMap { song($0) })
            var seen = Set<String>()
            add("Zuletzt gehört", await items("player/recently-played?limit=50").compactMap { song($0["track"]) }.filter { seen.insert($0).inserted })
        }
        // Playlist-Namen allein sagen zu wenig und kommen nur ergänzend dazu
        if !lines.isEmpty, SpotifyAuth.shared.canReadPlaylists { add("Playlists", await items("playlists?limit=30").compactMap { $0["name"]?.string }) }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    // MARK: - Audio-Analyse (Song-Abschnitte)

    /// Spotifys Analyse eines Songs: echte Abschnittsgrenzen mit Lautstärke, Tonart und Tempo.
    struct AudioAnalysis: Sendable {
        struct Section: Sendable {
            let start: Double, duration: Double, loudness: Double, tempo: Double
            let key: Int, mode: Int, confidence: Double
        }
        let duration: Double?
        /// Gemessenes Song-Tempo, falls Spotify sich halbwegs sicher ist.
        let tempo: Float?
        let sections: [Section]

        /// Kurzbeschreibung für das Modell: „0:00 leise, a-Moll, 92 BPM | 0:41 laut, C-Dur, 128 BPM“.
        var promptText: String {
            let loudest = sections.map(\.loudness).max() ?? 0
            let keys = ["C", "Cis", "D", "Es", "E", "F", "Fis", "G", "As", "A", "B", "H"]
            return sections.map { s in
                let diff = s.loudness - loudest
                var parts = [MoodTimeline.clock(s.start), diff > -2 ? "laut" : diff > -5 ? "mittel" : diff > -10 ? "leise" : "sehr leise"]
                if (0..<12).contains(s.key), s.mode == 0 || s.mode == 1 {
                    parts.append(s.mode == 1 ? "\(keys[s.key])-Dur" : "\(keys[s.key].lowercased())-Moll")
                }
                if s.tempo > 0 { parts.append("\(Int(s.tempo.rounded())) BPM") }
                return parts.joined(separator: ", ")
            }.joined(separator: " | ")
        }
    }

    private static var analysisCache: [String: AudioAnalysis] = [:]
    private static var analysisMisses: Set<String> = []
    /// Spotify hat den Endpunkt für viele Apps abgeschaltet (403) – dann in dieser Sitzung nicht mehr fragen.
    private static var analysisBlocked = false

    /// Abschnitte eines Songs aus Spotifys Audio-Analyse, je Song nur einmal abgefragt. `nil`, wenn nicht verfügbar.
    static func audioAnalysis(uri: String) async -> AudioAnalysis? {
        let p = uri.split(separator: ":")
        guard p.count == 3, p[1] == "track", !analysisBlocked, !analysisMisses.contains(uri) else { return nil }
        if let hit = analysisCache[uri] { return hit }
        guard SpotifyAuth.shared.isLoggedIn, let token = try? await SpotifyAuth.shared.token(),
              let res = try? await request(URL(string: "https://api.spotify.com/v1/audio-analysis/\(p[2])")!, token: token)
        else { return nil }
        // Die Antwort ist groß (bis ~1,5 MB: Segmente, Takte, Schläge) – nur Abschnitte und Tempo lesen, abseits des
        // Hauptthreads (dort zeichnet auch der Schwarm, sonst ruckelt er bei jedem Songwechsel)
        let data = res.data
        let decoded: AudioAnalysis? = res.status == 200 ? await Task.detached(priority: .utility) { Self.decodeAnalysis(data) }.value : nil
        guard let a = decoded else {
            if res.status == 403 {
                analysisBlocked = true
                log("Audio-Analyse für diese App gesperrt (403) – Stimmungsverlauf nur nach Titel")
            } else {
                analysisMisses.insert(uri)
                log("Audio-Analyse → \(res.status)")
            }
            return nil
        }
        if analysisCache.count > 50 { analysisCache.removeAll() }
        analysisCache[uri] = a
        log("Audio-Analyse: \(a.sections.count) Abschnitte, \(a.tempo.map { "\(Int($0)) BPM" } ?? "Tempo unsicher")")
        return a
    }

    /// Liest nur `track` und `sections` – Segmente, Takte und Schläge überspringt der Decoder, ohne sie aufzubauen.
    nonisolated private static func decodeAnalysis(_ data: Data) -> AudioAnalysis? {
        struct Raw: Decodable {
            struct T: Decodable { let tempo: Double?; let tempo_confidence: Double?; let duration: Double? }
            struct S: Decodable {
                let start: Double; let duration: Double?; let loudness: Double?; let tempo: Double?
                let key: Int?; let mode: Int?; let confidence: Double?
            }
            let track: T?
            let sections: [S]?
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }
        let sections = (raw.sections ?? []).map {
            AudioAnalysis.Section(start: $0.start, duration: $0.duration ?? 0, loudness: $0.loudness ?? 0, tempo: $0.tempo ?? 0,
                                  key: $0.key ?? -1, mode: $0.mode ?? -1, confidence: $0.confidence ?? 0)
        }
        let t = raw.track
        let tempo = (t?.tempo_confidence ?? 0) >= 0.2 ? t?.tempo.map { Float($0) } : nil
        return AudioAnalysis(duration: t?.duration, tempo: tempo.flatMap { $0 > 0 ? $0 : nil }, sections: sections)
    }

    /// Spielt Spotify gerade irgendetwas? `nil`, wenn das nicht feststellbar ist.
    static func isAnythingPlaying() async -> Bool? {
        guard SpotifyAuth.shared.isLoggedIn, let token = try? await SpotifyAuth.shared.token(),
              let s = try? await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token) else { return nil }
        if s.status == 204 { return false }
        return (try? JSON.parse(s.data))?["is_playing"]?.bool ?? false
    }

    /// Läuft genau dieser Song gerade?
    /// Nach dem Wecken bis zu 3 s abwarten, ob Spotify den Song schon selbst gestartet hat.
    private static func startedByWake(_ track: Track, token: String) async throws -> Bool {
        #if os(iOS) && canImport(SpotifyiOS)
        for i in 0..<7 {
            if try await isPlaying(track, token: token) { return true }
            if i < 6 { try await Task.sleep(for: .milliseconds(500)) }
        }
        return false
        #else
        return try await isPlaying(track, token: token)
        #endif
    }

    private static func isPlaying(_ track: Track, token: String, quiet: Bool = false) async throws -> Bool {
        let s = try await request(URL(string: "https://api.spotify.com/v1/me/player")!, token: token)
        guard let j = try? JSON.parse(s.data) else { return false }
        let current = track.isContext ? j["context"]?["uri"]?.string : j["item"]?["uri"]?.string
        let ok = j["is_playing"]?.bool == true && current == track.uri
        if ok && !quiet { log("Song läuft bereits") }
        return ok
    }

    /// Song im Kontext seines Albums starten – so gibt es danach einen „nächsten Song“ statt Stille.
    private static func playBody(_ track: Track) -> [String: JSON] {
        if track.isContext { return ["context_uri": .string(track.uri)] }
        guard let album = track.album else { return ["uris": [.string(track.uri)]] }
        return ["context_uri": .string(album), "offset": ["uri": .string(track.uri)]]
    }

    private static func putPlay(_ track: Track, device: String?, token: String, attempts: Int) async throws -> Int {
        var c = URLComponents(string: "https://api.spotify.com/v1/me/player/play")!
        if let device { c.queryItems = [.init(name: "device_id", value: device)] }
        var status = 0
        for attempt in 0..<attempts {
            let res = try await request(c.url!, method: "PUT", token: token, body: playBody(track))
            status = res.status
            log("PUT play (Versuch \(attempt + 1)) → \(status) \(String(data: res.data, encoding: .utf8)?.prefix(120) ?? "")")
            if (200..<300).contains(status) || status == 403 { break }
            // 404/5xx = Gerät noch nicht bereit → kurz warten und erneut versuchen
            if attempt < attempts - 1 { try await Task.sleep(for: .seconds(Double(attempt + 1))) }
        }
        return status
    }

    /// ID des Spotify-Geräts auf diesem iPhone/iPad/Mac (oder des aktiven, falls keins passt).
    private static func localDevice(token: String) async throws -> String? {
        let (data, _) = try await request(URL(string: "https://api.spotify.com/v1/me/player/devices")!, token: token)
        let devices = (try JSON.parse(data))["devices"]?.array ?? []
        log("Geräte: " + devices.map { "\($0["name"]?.string ?? "?") [\($0["type"]?.string ?? "?"), aktiv: \($0["is_active"]?.bool ?? false), eingeschränkt: \($0["is_restricted"]?.bool ?? false)]" }.joined(separator: "; "))
        #if os(iOS)
        let ownType = UIDevice.current.userInterfaceIdiom == .pad ? "Tablet" : "Smartphone"
        let ownName = UIDevice.current.name
        #else
        let ownType = "Computer"
        let ownName = Host.current().localizedName ?? ""
        #endif
        let usable = devices.filter { $0["is_restricted"]?.bool != true && $0["id"]?.string != nil }
        // iPadOS/iOS geben Apps nur „iPad“/„iPhone“ als Gerätenamen – daher mehrstufig suchen.
        if let d = usable.first(where: { $0["name"]?.string == ownName }) { return d["id"]?.string }
        let sameType = usable.filter { ($0["type"]?.string ?? "").caseInsensitiveCompare(ownType) == .orderedSame }
        if let d = sameType.first(where: { $0["is_active"]?.bool == true }) ?? sameType.first { return d["id"]?.string }
        #if os(iOS)
        // Spotify meldet iPads teils als „Smartphone“ – dann das einzige Mobilgerät nehmen.
        let mobile = usable.filter { ["smartphone", "tablet"].contains(($0["type"]?.string ?? "").lowercased()) }
        if mobile.count == 1 { return mobile[0]["id"]?.string }
        #endif
        return nil
    }

    private static func candidates(_ query: String, token: String) async throws -> [Track] {
        var c = URLComponents(string: "https://api.spotify.com/v1/search")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "type", value: "track"),
                        .init(name: "limit", value: "10"),
                        // Land aus den Geräteeinstellungen – „from_token“ bräuchte den Scope user-read-private (→ 403)
                        .init(name: "market", value: Locale.current.region?.identifier ?? "DE")]
        let (data, status) = try await request(c.url!, token: token)
        if status != 200 { log("Suche → \(status) \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")") }
        return (try JSON.parse(data)["tracks"]?["items"]?.array ?? []).compactMap { item -> Track? in
            guard let uri = item["uri"]?.string else { return nil }
            return Track(uri: uri, name: item["name"]?.string ?? "",
                         artist: (item["artists"]?.array ?? []).compactMap { $0["name"]?.string }.joined(separator: ", "),
                         album: item["album"]?["uri"]?.string)
        }
    }

    static func search(_ query: String, token: String) async throws -> Track? {
        let items = try await candidates(query, token: token)
        // Spotifys Reihenfolge ist bei freien Suchbegriffen unzuverlässig → bester Wort-Treffer gewinnt,
        // bei Gleichstand bleibt Spotifys Reihenfolge (Popularität) entscheidend.
        let wanted = words(query)
        let best = items.enumerated().max { a, b in
            let sa = score(a.element, wanted), sb = score(b.element, wanted)
            return sa != sb ? sa < sb : a.offset > b.offset
        }?.element
        log("Kandidaten: " + items.prefix(10).map { "\($0.name) – \($0.artist) [\(String(format: "%.2f", score($0, wanted)))]" }.joined(separator: " | "))
        if let best { log("Suche „\(query)“ → \(best.name) – \(best.artist) (aus \(items.count) Treffern)") }
        return best
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 })
    }

    /// Anteil der Suchwörter, die in Titel + Interpret vorkommen; Titeltreffer zählen doppelt.
    private static func score(_ t: Track, _ wanted: Set<String>) -> Double {
        guard !wanted.isEmpty else { return 0 }
        let title = words(t.name), artist = words(t.artist)
        let hits = wanted.reduce(0.0) { $0 + (title.contains($1) ? 2 : artist.contains($1) ? 1 : 0) }
        // Live-, Karaoke- und Cover-Versionen leicht abwerten
        let penalty = ["karaoke", "instrumental", "cover", "tribute"].contains { title.contains($0) || artist.contains($0) } ? 1.5 : 0
        return hits - penalty
    }

    private static func request(_ url: URL, method: String = "GET", token: String,
                                body: [String: JSON]? = nil) async throws -> (data: Data, status: Int) {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSON.object(body).data()
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: - Fallback ohne Login

    private static func openOnly(_ wish: String) async -> String {
        // Ohne Login lässt sich nichts einreihen – wenigstens den ersten Song öffnen
        let songs = SongList.split(wish)
        let query = songs.first ?? wish
        let note = songs.count > 1 ? " Mehrere Songs nacheinander gehen nur mit Spotify-Anmeldung." : ""
        let playlist = PlaylistWish.parse(query)?.name
        if playlist == nil, let track = try? await searchWithClientCredentials(query) {
            #if os(macOS)
            await openHidden(track.uri)
            #else
            openURL(track.uri)
            #endif
            return "„\(track.name)“ von \(track.artist) in Spotify geöffnet.\(note)"
        }
        let term = playlist ?? query
        let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? term
        openURL("spotify:search:\(encoded)")
        return "Spotify-Suche nach „\(term)“ geöffnet. Für automatisches Abspielen in den Einstellungen bei Spotify anmelden.\(note)"
    }

    private static func searchWithClientCredentials(_ query: String) async throws -> Track? {
        let id = Keychain.get("spotifyClientId"), secret = Keychain.get("spotifyClientSecret")
        guard !id.isEmpty, !secret.isEmpty else { return nil }
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("Basic " + Data("\(id):\(secret)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("grant_type=client_credentials".utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let token = try JSON.parse(data)["access_token"]?.string else { return nil }
        return try await search(query, token: token)
    }

    #if os(macOS)
    private static let bundleID = "com.spotify.client"
    private static var keepBehind: Task<Void, Never>?

    /// Spotify starten, ohne dass es nach vorn kommt.
    private static func launchHidden() async { await openHidden(nil) }

    /// Spotify starten oder einen Link darin öffnen – OSKAR (oder was gerade vorn ist) bleibt vorn.
    private static func openHidden(_ link: String?) async {
        let ws = NSWorkspace.shared
        guard let app = ws.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let front = ws.frontmostApplication
        // Schaut der Nutzer gerade selbst in Spotify, bleibt es, wo es ist
        let watching = front?.bundleIdentifier == bundleID
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        // War das Fenster schon offen, nur eingreifen, wenn es nach vorn springt
        let wasVisible = running.map { !$0.isHidden } ?? false
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.hides = !wasVisible
        cfg.addsToRecentItems = false
        if !watching { holdBack(front: front, hide: !wasVisible) }
        if let url = link.flatMap({ URL(string: $0) }) {
            _ = try? await ws.open([url], withApplicationAt: app, configuration: cfg)
        } else {
            _ = try? await ws.openApplication(at: app, configuration: cfg)
        }
        log("Spotify im Hintergrund geöffnet")
    }

    /// Spotify hält sich beim Start nicht immer an „versteckt“ und holt sich nach vorn, sobald sein Fenster fertig ist.
    /// Einige Sekunden aufpassen und sofort zurückwechseln – außer der Nutzer klickt selbst darauf.
    private static func holdBack(front: NSRunningApplication?, hide: Bool) {
        keepBehind?.cancel()
        let begun = Date()
        keepBehind = Task {
            while !Task.isCancelled, Date().timeIntervalSince(begun) < 12 {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                    let active = app.isActive
                    let click = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
                    if active, click < 0.5, click < Date().timeIntervalSince(begun) { return }
                    if active || (hide && !app.isHidden) { app.hide() }
                    if active {
                        front?.activate()
                        log("Spotify wollte nach vorn – zurückgewechselt")
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    #endif

    private static func openURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    private static func err(_ m: String) -> NSError {
        NSError(domain: "OSKAR.Spotify", code: 2, userInfo: [NSLocalizedDescriptionKey: m])
    }
}
