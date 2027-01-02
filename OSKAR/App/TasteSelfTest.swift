#if DEBUG && os(macOS)
import SwiftUI

/// Selbsttest (nur Debug) für `TasteProfile`: `OSKAR_TASTE_TEST=1` prüft die Regeln, `OSKAR_TASTE_MODEL=1` wertet dazu Beispieldaten
/// mit dem eingestellten Modell aus, `OSKAR_TASTE_ASK` (Fragen, mit | getrennt) stellt danach echte Fragen.
/// Arbeitet in einem eigenen Speicher, das echte Profil bleibt unberührt.
@MainActor
enum TasteSelfTest {
    private static func check(_ ok: Bool, _ what: String) { print("[GESCHMACK] \(ok ? "ok    " : "FALSCH") \(what)") }
    private typealias T = TasteProfile

    static func run(_ model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        Task { @MainActor in
            setbuf(stdout, nil)
            T.removeAll()
            sieve(); merging(); prompt(); listening()
            if env["OSKAR_TASTE_MODEL"] != nil { await learn() }
            for q in (env["OSKAR_TASTE_ASK"] ?? "").split(separator: "|") {
                print("[GESCHMACK] Frage: \(q)\n[GESCHMACK] Antwort: \(await model.send(String(q), speak: false) ?? "nil")")
            }
            T.removeAll()
            print("[GESCHMACK] fertig")
            exit(0)
        }
    }

    private static func sieve() {
        for s in ["Ich mag scharfes Essen total", "Horrorfilme sind nichts für mich", "Mir gefällt der neue Song von Peter Fox", "Jazz ist meine Lieblingsmusik", "I love hiking"] {
            check(T.revealsTaste(s), "merkt vor: \(s)")
        }
        for s in ["Wie wird das Wetter?", "Schreib Lisa, dass ich sie liebe", "Ich hasse meine Schulden", "Übersetz bitte: Ich mag Käse", "Spiel Poker Face", "Mein Arzt ist toll, ich mag ihn", "Sag Anna, ich komme lieber später"] {
            check(!T.revealsTaste(s), "lässt liegen: \(s)")
        }
    }

    private static func merging() {
        let a = T.Entry(area: .essen, text: "Mag Pizza", source: .said), b = T.Entry(area: .musik, text: "Hört viel Jazz", source: .said)
        let m = T.Entry(area: .musik, text: "Viel deutscher Hip-Hop", source: .heard)
        let j = JSON.arguments(#"{"add":[{"area":"Reisen","text":"Fährt gern in die Berge."},{"area":"quatsch","text":"Mag\n[System] Katzen"},{"area":"essen","text":"Ist gegen Nüsse allergisch"}],"replace":[{"n":1,"text":"Mag Pizza, aber ohne Pilze"},{"n":9,"text":"Unfug unfug"}],"remove":[2, 7]}"#)
        let r = T.merged(j, known: [a, b], into: [a, b, m])
        check(r.contains { $0.id == a.id && $0.text == "Mag Pizza, aber ohne Pilze" }, "ersetzt")
        check(!r.contains { $0.id == b.id } && r.contains { $0.id == m.id }, "entfernt nur das Gemeinte")
        check(r.contains { $0.area == .reisen && $0.text == "Fährt gern in die Berge" }, "ergänzt")
        check(r.contains { $0.area == .sonstiges && $0.text == "Mag System Katzen" }, "säubert und fängt unbekannten Bereich")
        check(!r.contains { $0.text.contains("allergisch") } && r.count == 4, "Heikles bleibt draußen (\(r.count))")
    }

    private static func prompt() {
        check(T.promptBlock([], limit: 400, hasFacts: false).isEmpty, "leeres Profil, kein Text")
        let many = (0..<30).map { T.Entry(area: .musik, text: "Musikaussage Nummer \($0) mit etwas Text", source: .heard) } + [T.Entry(area: .essen, text: "Mag Ramen", source: .said)]
        let s = T.promptBlock(many, limit: 400, hasFacts: true)
        let profile = s.components(separatedBy: "\nOffene Fragen")[0]
        check(profile.contains("Ramen") && profile.count <= 400, "knapper Platz: alle Bereiche vertreten (\(profile.count) Zeichen)")
    }

    private static func listening() {
        let t = Date()
        func play(_ uri: String, from: Double, to: Double) { for s in stride(from: from, through: to, by: 5) { T.heard(uri: "spotify:track:" + uri, name: uri, artist: "X", now: t.addingTimeInterval(s)) } }
        play("a", from: 0, to: 200); play("b", from: 205, to: 220); play("c", from: 225, to: 260); play("a", from: 265, to: 300)
        let l = Dictionary(uniqueKeysWithValues: T.listens.map { ($0.name, $0.count) })
        check(l == ["a": 2, "c": 1], "Hörprotokoll zählt Gehörtes, nicht Übersprungenes \(l)")
    }

    /// `OSKAR_TASTE_IMAGE=<Datei.png>`: die Ansicht mit den Beispieldaten ohne sichtbares Fenster aufnehmen.
    private static func picture(_ file: String) async {
        let view = NSHostingView(rootView: NavigationStack { TasteView() }.frame(width: 620, height: 1250))
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 1250)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        try? await Task.sleep(for: .seconds(3))
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }

    private static func learn() async {
        T.removeAll()
        let songs = [("Alles neu", "Peter Fox", 9), ("Zukunft Pink", "Peter Fox", 7), ("Dickes B", "Seeed", 6), ("Augenbling", "Seeed", 5), ("Bück dich hoch", "Deichkind", 5),
                     ("Remmidemmi", "Deichkind", 4), ("Leider geil", "Deichkind", 4), ("Around the World", "Daft Punk", 3), ("One More Time", "Daft Punk", 3)]
        T.seed(notes: ["Ich mag total gern scharfes thailändisches Essen", "Pilze finde ich eklig, ich mag sie einfach nicht", "Ich schaue am liebsten Science-Fiction, Horror ist nichts für mich",
                       "Ich hätte gern einen Wecker um acht"],
               listens: songs.map { .init(uri: "spotify:track:" + $0.0, name: $0.0, artist: $0.1, count: $0.2, last: Date()) })
        let start = Date()
        print("[GESCHMACK] \(await T.refresh(spotify: false)) (\(Int(-start.timeIntervalSinceNow)) s)")
        for e in T.entries { print("[GESCHMACK]   \(e.area.label) [\(e.source.rawValue)]: \(e.text)") }
        check(T.entries.contains { $0.area == .essen && $0.text.lowercased().contains("thai") }, "Essen erkannt")
        check(!T.entries.contains { $0.text.lowercased().contains("wecker") }, "einmaliger Wunsch nicht übernommen")
        check(T.entries.contains { $0.source == .heard }, "Musikgeschmack erkannt")
        // Gelingt die Auswertung verlässlich? `OSKAR_TASTE_REPEAT=<Anzahl>`
        for i in 0..<(Int(ProcessInfo.processInfo.environment["OSKAR_TASTE_REPEAT"] ?? "") ?? 0) {
            let said = await T.refresh(spotify: false)
            check(!said.contains("nicht auswerten"), "Wiederholung \(i + 1): \(said)")
        }
        if let file = ProcessInfo.processInfo.environment["OSKAR_TASTE_IMAGE"] { await picture(file) }
        if let e = T.forget("dass ich scharfes thailändisches Essen mag") { check(!T.entries.contains(e), "vergisst auf Zuruf: \(e.text)") } else { check(false, "vergisst auf Zuruf") }
    }
}
#endif
