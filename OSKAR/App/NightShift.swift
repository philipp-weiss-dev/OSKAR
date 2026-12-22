import Foundation
import Observation
#if os(iOS)
import UIKit
#elseif os(macOS)
import CoreGraphics
#endif

// Nachtschicht: Der Nutzer gibt ausdrücklich eine Aufgabe ab („kümmer dich heute Nacht drum: …“), OSKAR arbeitet sie
// nachts ab und berichtet morgens. Hier: Aufgabenliste, Zeitfenster, Grenzen, Bericht. Die Arbeit selbst – mit einer
// festen Liste rein lesender Werkzeuge – steckt in NightShiftRunner.

extension Prefs {
    private static var nightStore: UserDefaults { .standard }
    /// Eingeplante Aufgaben im Zeitfenster von selbst anfangen (ohne Aufgaben passiert nie etwas).
    static var nightShiftAuto: Bool {
        get { nightStore.object(forKey: "nightShiftAuto") as? Bool ?? true }
        set { nightStore.set(newValue, forKey: "nightShiftAuto") }
    }
    /// Zeitfenster in Minuten seit Mitternacht (Standard 23:00–06:00).
    static var nightShiftStart: Int {
        get { nightStore.object(forKey: "nightShiftStart") as? Int ?? 23 * 60 }
        set { nightStore.set(min(1439, max(0, newValue)), forKey: "nightShiftStart") }
    }
    static var nightShiftEnd: Int {
        get { nightStore.object(forKey: "nightShiftEnd") as? Int ?? 6 * 60 }
        set { nightStore.set(min(1439, max(0, newValue)), forKey: "nightShiftEnd") }
    }
    /// Grenzen: Runden = Anfragen an Claude, Tokens = alles, was die API als Verbrauch meldet (auch aus dem Cache gelesen).
    static var nightTaskRounds: Int {
        get { min(40, max(3, nightStore.object(forKey: "nightTaskRounds") as? Int ?? 12)) }
        set { nightStore.set(newValue, forKey: "nightTaskRounds") }
    }
    static var nightTaskTokens: Int {
        get { min(1_000_000, max(50_000, nightStore.object(forKey: "nightTaskTokens") as? Int ?? 150_000)) }
        set { nightStore.set(newValue, forKey: "nightTaskTokens") }
    }
    /// Pro Nacht nie weniger als pro Aufgabe – sonst käme eine Aufgabe nie zum Zug.
    static var nightTotalRounds: Int {
        get { max(nightTaskRounds, min(200, nightStore.object(forKey: "nightTotalRounds") as? Int ?? 36)) }
        set { nightStore.set(newValue, forKey: "nightTotalRounds") }
    }
    static var nightTotalTokens: Int {
        get { max(nightTaskTokens, min(4_000_000, nightStore.object(forKey: "nightTotalTokens") as? Int ?? 400_000)) }
        set { nightStore.set(newValue, forKey: "nightTotalTokens") }
    }
    /// Das schnelle, kleine Modell statt des großen nehmen.
    static var nightFastModel: Bool {
        get { nightStore.bool(forKey: "nightFastModel") }
        set { nightStore.set(newValue, forKey: "nightFastModel") }
    }
}

// MARK: - Daten

struct NightSource: Codable, Equatable, Hashable {
    var title: String
    var url: String
}

/// Was am Ende dabei herauskam – immer nur ein Entwurf bzw. Fund, nie eine ausgeführte Handlung.
struct NightResult: Codable, Equatable {
    enum Status: String, Codable { case done, partial, blocked }
    var status: Status
    var summary: String
    var text: String
    var decisions: [String]
    /// Tatsächlich gelesene Seiten (führt der Code, nicht das Modell).
    var sources: [NightSource]
}

struct NightTask: Codable, Identifiable, Equatable {
    enum State: String, Codable { case queued, running, finished, failed }
    var id = UUID()
    var text: String
    var created = Date()
    var state = State.queued
    /// „Jetzt anfangen“: unabhängig vom Zeitfenster.
    var runNow = false
    /// Vom Nutzer angehalten – läuft erst nach „jetzt anfangen“ weiter.
    var held = false
    var rounds = 0
    var tokens = 0
    /// Davon aus dem Cache gelesen.
    var cachedTokens = 0
    /// Geschätzter Verbrauch der gerade laufenden Anfrage. Steht er nach einem Absturz noch hier, wird er mitgezählt.
    var inFlight = 0
    /// Private Daten (Kalender, Erinnerungen, Wetter am Standort) wurden gelesen → für diese Aufgabe nie wieder ins Internet.
    var webLocked = false
    /// Wie oft OSKAR hintereinander mitten in der Arbeit beendet wurde, ohne dass eine Runde fertig wurde.
    var crashes = 0
    var failures = 0
    var notBefore: Date?
    /// Nacht und Grenzen, mit denen der Rest nicht mehr für diese Aufgabe reichte – solange beides gilt, ruht sie.
    var parked: String?
    /// Warum sie gerade nicht läuft (für Ansicht und Bericht).
    var note = ""
    var result: NightResult?
    var finished: Date?
    var reported = false

    var isOpen: Bool { state == .queued || state == .running }
}

/// Verbrauch einer Nacht (von Mittag bis Mittag).
struct NightLedger: Codable, Equatable {
    var key = ""
    var rounds = 0
    var tokens = 0
}

// MARK: - Zeitfenster

enum NightWindow {
    static func contains(_ minute: Int, start: Int, end: Int) -> Bool {
        if start == end { return false }
        return start < end ? minute >= start && minute < end : minute >= start || minute < end
    }

    static func minute(of date: Date, calendar: Calendar = .current) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// Eine Nacht geht von Mittag bis Mittag – 23 Uhr und 5 Uhr danach gehören zusammen.
    static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let d = calendar.date(byAdding: .hour, value: -12, to: date) ?? date
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Das letzte vollständig vergangene Fenster.
    static func last(before now: Date, start: Int, end: Int, calendar: Calendar = .current) -> (start: Date, end: Date)? {
        guard start != end else { return nil }
        for back in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now),
                  let e = calendar.date(bySettingHour: end / 60, minute: end % 60, second: 0, of: day), e <= now,
                  let startDay = start < end ? day : calendar.date(byAdding: .day, value: -1, to: day),
                  let s = calendar.date(bySettingHour: start / 60, minute: start % 60, second: 0, of: startDay) else { continue }
            return (s, e)
        }
        return nil
    }

    static func text(_ minute: Int) -> String { String(format: "%d:%02d", minute / 60, minute % 60) }
}

// MARK: - Darf der nächste Schritt laufen?

/// Reine Entscheidung vor jedem Schritt (Anfrage an Claude, Werkzeug).
struct NightGate {
    enum Decision: Equatable { case go, pause(String), stop(String) }

    var runNow = false
    var inWindow = true
    var hasKey = true
    var appActive = true
    var foregroundBusy = false
    /// Sekunden seit dem letzten Kontakt mit OSKAR.
    var sinceContact: TimeInterval = .infinity
    /// Sekunden seit der letzten Eingabe am Gerät (nur Mac).
    var systemIdle: TimeInterval = .infinity

    static let noKey = "Kein Anthropic-Key hinterlegt"

    var decision: Decision {
        if !hasKey { return .stop(Self.noKey) }
        if !runNow && !inWindow { return .stop("Wartet auf die Nacht") }
        if !appActive { return .pause("OSKAR ist nicht im Vordergrund") }
        if foregroundBusy { return .pause("Pausiert – du sprichst gerade mit OSKAR") }
        // „Jetzt anfangen“ heißt: Der Nutzer sitzt noch da. Dann stört nur ein laufendes Gespräch, nicht die Arbeit am Mac.
        if sinceContact < (runNow ? 20 : 120) { return .pause("Pausiert – du bist gerade aktiv") }
        if !runNow && systemIdle < 120 { return .pause("Pausiert – du bist gerade aktiv") }
        return .go
    }
}

// MARK: - Sprache verstehen

enum NightRequest: Equatable {
    case enqueue(String, now: Bool)
    /// „Kümmer dich heute Nacht drum“ – ohne zu sagen, worum.
    case needsTask(now: Bool)
    case startNow
    case stop
    case report
}

/// Erkennt Nachtschicht-Befehle ohne Modell. Lieber einmal zu wenig: Eingereiht wird nur, wenn OSKAR eindeutig nachts
/// ARBEITEN soll. Die Zeitangabe muss deshalb am Auftrag hängen („kümmer dich heute Nacht um …“, „recherchier heute Nacht …“),
/// nicht am Gesuchten („ein Hotel für heute Nacht“, „overnight trains“). Alles Zweideutige geht ans Modell.
enum NightParser {
    private static let sleeping = #"(?:während ich schlafe|while i(?:['’]m| am) (?:asleep|sleeping)|while i sleep)"#
    private static let night = #"(?:heute nacht|diese nacht|über nacht|ueber nacht|in der nacht|overnight|tonight|during the night|"# + sleeping + ")"
    /// Beim ausdrücklichen „kümmer dich / arbeite“ zählen auch eine Frist am Morgen und „im Hintergrund“ (dann sofort).
    private static let background = #"(?:im hintergrund|in the background)"#
    private static let mark = "(?:" + night + "|bis morgen früh|by tomorrow morning|" + background + ")"
    private static let filler = #"(?:(?:bitte|mal|für mich|please|for me)\s+)*"#
    private static let sep = #"\s*[:,.–-]*\s*"#
    /// Denkarbeit. „such“, „finde“, „prüf“, „lies“, „check“ fehlen bewusst – die meinen meist jetzt.
    private static let work = #"(?:recherchier\w*|vergleich\w*|analysier\w*|erarbeite\w*|entw[ie]rf\w*|sammel\w*|sammle|find\w*|stell\w*|fass\w*|bereite|arbeite|research|compare|prepare|analy[sz]e|summari[sz]e|draft|investigate|look into)"#
    private static let infinitive = #"\b(?:recherchieren|vergleichen|analysieren|zusammenstellen|zusammenfassen|vorbereiten|ausarbeiten|erarbeiten|herausfinden|rausfinden)(?=$|\s*[:,])"#
    /// „heute Nacht offene Tankstellen“, „tonight open bars“: Die Zeit gehört zum Gesuchten.
    private static let attribute = #"^(?:noch\s+|still\s+)?(?:offen\w*|geöffnet\w*|verfügbar\w*|frei\w*|fahrend\w*|laufend\w*|stattfindend\w*|sichtbar\w*|open|available|running|visible)\b"#
    /// „über Nacht Parkplätze“, „über Nacht Züge“: Übernachten, nicht nachts arbeiten.
    private static let stayOver = #"^(?:\w+e[nrs]?\s+)?(?:park|zug|züge|bus|flug|flüge|hotel|hostel|pension|unterk|unterbr|zimmer|fähr|camping|stellpl|betreu|pflege|aufenthalt|liefer|versand)"#
    /// Womit nach „overnight“/„tonight“ ein neues Satzglied beginnt – ein nacktes Hauptwort könnte dazugehören („overnight trains“).
    private static let opener = #"^(?:der|die|das|den|dem|ein\w*|mein\w*|dein\w*|unser\w*|alle\w*|mehrere|was|wie|wo|wer|welche\w*|ob|wann|warum|zu[mr]?|nach|mir|heraus|raus|the|an?|my|our|all|some|what|how|which|who|why|whether)\b"#

    static func match(_ raw: String) -> NightRequest? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 6, text.count <= 4000 else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace).count

        // Bericht, Anfangen, Anhalten
        if words <= 14 {
            if has(text, #"\b(nachtbericht|night report)\b"#) { return .report }
            if has(text, #"^(?:und |na |so |ok |oskar,? )*(?:was|what)\b.*\b(?:hast du|did you|have you)\b.*\b(?:heute nacht|letzte nacht|über nacht|in der nacht|overnight|last night)\b"#),
               has(text, #"\b(gemacht|geschafft|erledigt|gefunden|herausgefunden|rausgefunden|gearbeitet|done|do|find|found)\b"#) { return .report }
        }
        // Der ganze Satz muss der Befehl sein – „Leg einen Termin Nachtschicht am Freitag an“ ist keiner
        let shift = #"(?:(?:die|der|den|deine|deiner|deinen|the|your)\s+)?(?:nachtschicht|nachtaufgaben|night ?shift)"#
        let polite = #"^(?:(?:bitte|please|oskar|ok|okay)[,\s]+)*"#
        if has(text, polite + #"(?:stopp?\w*|halte?|beend\w*|brich|unterbrich|pausier\w*|pause|end)\s+(?:(?:bitte|jetzt|mal)\s+)*"# + shift + #"(?:\s+(?:bitte|jetzt|sofort|an|ab|now|please))*[.!]?$"#) { return .stop }
        if has(text, polite + #"(?:fange?|starte?|beginne?|begin|lege?)\s+(?:(?:bitte|jetzt|gleich|sofort|schon|mal|mit|now|with)\s+)*"# + shift + #"(?:\s+(?:bitte|jetzt|gleich|sofort|an|los|now|please))*[.!]?$"#) { return .startNow }

        // „Nachtschicht: …“, „Setz … auf die Nachtschicht“
        if let t = groups(text, #"^(?:für die |for the )?(?:nachtschicht|night ?shift)\s*:\s*(.+)$"#)?[0] { return task(t, now: false) }
        if let t = groups(text, #"^(?:bitte\s+)?(?:setz\w*|pack\w*|nimm|put|add)\s+(.+?)\s+(?:auf|on|to)\s+(?:die\s+|deine\s+|the\s+|your\s+)?(?:nachtliste|nachtschicht|night ?shift|night list)[.!]?$"#)?[0] {
            return task(t, now: false)
        }

        var s = replace(text, #"^(?:(?:hey|hallo|ok|okay|also|bitte|please|oskar|und|so)[,\s]+)+"#, "")
        var asked = false
        let withoutAsk = replace(s, #"^(?:(?:kannst|könntest|würdest|magst)\s+du|(?:can|could|would)\s+you)\s+"# + filler, "")
        if withoutAsk != s { asked = true; s = withoutAsk }
        // Andere Fragen („Wie wird das Wetter heute Nacht?“) sind keine Aufträge
        if s.hasSuffix("?") {
            guard asked else { return nil }
            s = String(s.dropLast())
        }

        // „… und fang jetzt damit an“
        let nowTail = #"[,.]?\s*(?:und\s+|and\s+)?(?:fang\s+(?:bitte\s+)?(?:jetzt|gleich|sofort)\s+(?:damit\s+)?an|start\s+(?:right\s+)?now)[.!]?$"#
        let wantsNow = has(s, nowTail)
        if wantsNow { s = replace(s, nowTail, "") }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n.!"))

        // „Heute Nacht recherchier …“ → „recherchier heute Nacht …“
        var leading = false
        if let g = groups(s, "^(\(mark))[,:]?\\s+(\(filler))(k(?:ü|ue)mmere?\\s+dich|work(?=\\s+on\\b)|\(work))\\s+(.+)$") {
            leading = true
            s = "\(g[2]) \(g[1])\(g[0]) \(g[3])"
        }

        if let (t, m) = delegated(s, asked: asked) { return task(t, now: wantsNow || has(m, "^" + background)) }
        // „Vergleich heute Nacht …, erinner mich“ → gehört den Weckern und Erinnerungen
        guard !has(text, #"\b(weck\w*|timer|alarm|erinner\w*|remind\w*|wake me)\b"#),
              let t = researched(s, asked: asked, leading: leading) else { return nil }
        return task(t, now: wantsNow)
    }

    /// „Kümmer dich heute Nacht um …“, „arbeite über Nacht an …“, „work on … tonight“ – Aufgabe ohne die Floskel, dazu die Zeitangabe.
    private static func delegated(_ s: String, asked: Bool) -> (String, String)? {
        let m = "(\(mark))"
        let care = #"^k(?:ü|ue)mmere?\s+dich\s+"# + filler
        // Zeitangabe zuerst, dann die Aufgabe
        var heads = [
            care + m + #",?\s+"# + filler + #"(?:darum|drum|um)\b"# + sep + "(.*)$",
            care + m + #"\s*:\s*(.+)$"#,
            "^arbeite\\s+" + filler + m + #",?\s+"# + filler + #"(?:weiter\s+)?(?:daran|dran|an)\b"# + sep + "(.*)$",
            "^arbeite\\s+" + filler + m + #"\s*:\s*(.+)$"#,
            "^work\\s+" + m + #"\s+on\b"# + sep + #"(?:(?:this|that|it)\s*(?=$|[:,.–-]))?"# + sep + "(.*)$",
            // „kümmer dich drum heute Nacht: …“, „take care of it tonight“
            care + #"(?:darum|drum)\s+"# + m + sep + "(.*)$",
            #"^(?:work\s+on|take\s+care\s+of|get\s+on\s+with)\s+(?:this|that|it)\s+"# + m + sep + "(.*)$",
        ]
        if asked {
            heads += [
                #"^dich\s+"# + filler + #"(?:(?:darum|drum)\s+)?"# + m + #"\s+"# + filler + #"(?:(?:darum|drum)\s+)?kümmern\b"# + sep + "(.*)$",
                #"^dich\s+"# + filler + m + #"\s+"# + filler + #"um\s+(.+?)\s+kümmern$"#,
                "^" + filler + m + #"\s+"# + filler + #"an\s+(.+?)\s+(?:weiter)?arbeiten$"#,
                "^" + filler + m + #"\s+"# + filler + #"(?:daran|dran)\s+(?:weiter)?arbeiten\b"# + sep + "(.*)$",
            ]
        }
        for p in heads { if let g = groups(s, p) { return (g[1], g[0]) } }
        // Zeitangabe am Ende: nur, wenn sie nicht zum Thema gehören kann („… für die Feier heute Nacht“)
        if let g = groups(s, #"^(?:arbeite\s+"# + filler + #"(?:weiter\s+)?(?:daran|dran|an)|work\s+on)\b\s*(.*?),?\s+"# + m + "$"),
           standsAlone(g[0], purpose: !has(g[1], "^(?:heute|diese|tonight)")) { return (g[0], g[1]) }
        if let g = groups(s, care + #"um\s+(?!ein)(.+?),?\s+((?:heute|diese) nacht|"# + sleeping + ")$"), standsAlone(g[0]) { return (g[0], g[1]) }
        return nil
    }

    /// „Recherchier heute Nacht …“, „stell mir heute Nacht … zusammen“, „compare … overnight“ – das Verb bleibt Teil der Aufgabe.
    private static func researched(_ s: String, asked: Bool, leading: Bool) -> String? {
        /// Gehört die Zeitangabe `when` vor `rest` zum Arbeiten und nicht zum Gesuchten?
        func timed(_ when: String, _ gap: String, _ rest: String) -> Bool {
            if has(when, "^" + sleeping) || gap.contains(":") || gap.contains(",") { return true }
            if has(rest, attribute) { return false }
            if leading || has(when, "^(?:heute|diese) nacht") || has(rest, opener) { return true }
            return has(when, "^(?:über|ueber|in der) ") && !has(rest, stayOver)
        }
        if let g = groups(s, "^(\(work)(?:\\s+mir)?\\s+\(filler))(\(night))(?!['’]s)(\\s*[,:]?\\s+)(.+)$"), complete(g[0], g[3]), timed(g[1], g[2], g[3]) {
            return g[0] + g[3]
        }
        if asked, let g = groups(s, "^(?:mir\\s+)?\(filler)(\(night))(\\s*[,:]?\\s+)(.+)$"), has(g[2], infinitive), timed(g[0], g[1], g[2]) {
            return g[2]
        }
        if let g = groups(s, "^(\(work)\\s+)(.+?),?\\s+\(sleeping)$"), complete(g[0], g[1]), standsAlone(g[1]) { return g[0] + g[1] }
        if let g = groups(s, #"^((?:research|compare|draft)\s+)(.+?),?\s+overnight$"#), standsAlone(g[1]) { return g[0] + g[1] }
        return nil
    }

    /// Trennbare Verben nur mit ihrem zweiten Teil: „stell … zusammen“ ja, „stell … auf 18 Grad“ nein.
    private static func complete(_ verb: String, _ rest: String) -> Bool {
        let end = #"\s+%@(?=$|\s*[:,.])"#
        func ends(_ p: String) -> Bool { has(rest, end.replacingOccurrences(of: "%@", with: p)) }
        if has(verb, "^(?:stell|fass)") { return ends("zusammen") }
        if has(verb, "^bereite") { return ends("vor") }
        if has(verb, "^arbeite") { return ends("aus") }
        if has(verb, "^find") { return has(rest, #"^(?:heraus|raus)\b"#) }
        return true
    }

    /// Kein Nebensatz und nichts, wozu eine Zeitangabe am Satzende gehören könnte („… where I can stay overnight“).
    /// `purpose`: „für …“/„for …“ ist erlaubt, weil „über Nacht“ anders als „heute Nacht“ nicht dazugehört.
    private static func standsAlone(_ s: String, purpose: Bool = false) -> Bool {
        if !purpose, has(s, #"\b(?:für|for|zur?|zum|to)\b"#) { return false }
        return !has(s, #",|\b(?:that|which|where|who|what|why|how|when|happen\w*|stay\w*|sleep\w*|schlaf\w*|park\w*|hotels?|hostels?|trains?|bus(?:es)?|flights?|züge?n?|flüge?n?|part(?:y|ies)|feiern?|noise|music|sound\w*|geräusch\w*|musik)\b"#)
    }

    private static func task(_ raw: String, now: Bool) -> NightRequest {
        let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n:,;.!–-„“\"")).replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        let bare = t.lowercased()
        if t.filter(\.isLetter).count < 3 || ["das", "dies", "es", "darum", "drum", "daran", "dran", "this", "that", "it", "den", "die"].contains(bare) {
            return .needsTask(now: now)
        }
        return .enqueue(t.prefix(1).uppercased() + t.dropFirst(), now: now)
    }

    // Kleine Regex-Helfer (Groß-/Kleinschreibung egal)
    private static func has(_ s: String, _ p: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
    private static func replace(_ s: String, _ p: String, _ r: String) -> String {
        s.replacingOccurrences(of: p, with: r, options: [.regularExpression, .caseInsensitive])
    }
    /// Alle Klammern der ersten Fundstelle (leer, wenn eine nicht vorkam).
    private static func groups(_ s: String, _ p: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1 else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }
}

// MARK: - Morgenbericht

enum NightReport {
    /// Kurz und zum Vorlesen; Einzelheiten stehen in der Ansicht. nil, wenn es nichts zu sagen gibt.
    static func text(finished: [NightTask], waiting: [NightTask], english: Bool, morning: Bool) -> String? {
        guard !finished.isEmpty || !waiting.isEmpty else { return nil }
        var out: [String] = morning ? [english ? "Good morning." : "Guten Morgen."] : []
        let decisions = finished.flatMap { t in (t.result?.decisions ?? []) }.map { spoken($0, 160) }.filter { !$0.isEmpty }

        if finished.count == 1, let t = finished.first {
            let name = title(t.text)
            let summary = spoken(t.result?.summary ?? "", 260)
            switch (t.state, t.result?.status) {
            case (.failed, _), (_, nil):
                out.append(english ? "Your task “\(name)” didn't work out: \(spoken(t.note, 140))" : "Deine Aufgabe „\(name)“ hat nicht geklappt: \(spoken(t.note, 140))")
            case (_, .done?):
                out.append(english ? "I worked on “\(name)”." : "Ich habe mich um „\(name)“ gekümmert.")
                out.append(summary)
            case (_, .partial?):
                out.append(english ? "I only got part of the way with “\(name)”." : "Mit „\(name)“ bin ich nur zum Teil fertig geworden.")
                out.append(summary)
            case (_, .blocked?):
                out.append(english ? "I got stuck on “\(name)”." : "Bei „\(name)“ kam ich nicht weiter.")
                out.append(summary)
            }
        } else if finished.count > 1 {
            let done = finished.filter { $0.state == .finished && $0.result?.status == .done }
            let rest = finished.filter { t in !done.contains { $0.id == t.id } }
            if !done.isEmpty {
                let names = list(done.map(\.text), english)
                out.append(english ? "Done: \(names)." : "Fertig: \(names).")
            }
            if !rest.isEmpty {
                let names = list(rest.map(\.text), english)
                out.append(english ? "Not fully done: \(names)." : "Nicht ganz geschafft: \(names).")
            }
        }
        if let first = decisions.first {
            if decisions.count == 1 { out.append((english ? "I need one decision from you: " : "Eine Entscheidung brauche ich von dir: ") + first) }
            else { out.append((english ? "I need \(decisions.count) decisions from you. The first: " : "\(decisions.count) Entscheidungen brauche ich von dir. Die erste: ") + first) }
        }
        if !waiting.isEmpty {
            let names = list(waiting.map(\.text), english)
            let why = waiting.first.map(\.note) ?? ""
            out.append(english ? "Still waiting: \(names)." : "Noch offen: \(names).\(why.isEmpty ? "" : " \(why).")")
        }
        if !finished.isEmpty { out.append(english ? "The details are under Night shift." : "Die Einzelheiten stehen unter Nachtschicht.") }
        return out.filter { !$0.isEmpty }.map { s in ".!?…".contains(s.last ?? ".") ? s : s + "." }.joined(separator: " ")
    }

    private static func list(_ texts: [String], _ english: Bool) -> String {
        var names = texts.prefix(3).map { "„" + title($0) + "“" }
        if texts.count > 3 { names.append(english ? "\(texts.count - 3) more" : "\(texts.count - 3) weitere") }
        return names.joined(separator: ", ")
    }

    static func title(_ s: String) -> String { clip(s.components(separatedBy: .newlines).first ?? s, 60) }

    /// Fürs Vorlesen: ohne Adressen, Auszeichnung und Regie-Marken wie [lachen] – der Text stammt teils aus dem Netz.
    static func spoken(_ s: String, _ limit: Int) -> String {
        let t = s.replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[*_#`|<>⟨⟩]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" ([.,;:!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard t.count > limit else { return t }
        // Möglichst am Satzende kürzen
        let cut = String(t.prefix(limit))
        if let r = cut.range(of: #"^.{40,}[.!?](?=\s)"#, options: .regularExpression) { return String(cut[r]) }
        return clip(t, limit)
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        guard s.count > n else { return s }
        let cut = s.prefix(n)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + " …"
    }
}

// MARK: - Ablage

/// Alles bleibt in Application Support auf diesem Gerät (auch nicht im Backup).
struct NightFiles: Sendable {
    let dir: URL

    init(dir: URL? = nil) {
        self.dir = dir ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR/Nachtschicht", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var d = self.dir
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
    }

    struct Queue: Codable {
        var tasks: [NightTask] = []
        var ledger = NightLedger()
    }

    var queue: URL { dir.appendingPathComponent("aufgaben.json") }
    private func checkpoint(_ id: UUID) -> URL { dir.appendingPathComponent("stand-\(id.uuidString).json") }

    func loadQueue() -> Queue? {
        guard let data = try? Data(contentsOf: queue) else { return nil }
        if let q = try? JSONDecoder().decode(Queue.self, from: data) { return q }
        // Unlesbar → beiseitelegen statt überschreiben
        let broken = dir.appendingPathComponent("aufgaben-defekt.json")
        try? FileManager.default.removeItem(at: broken)
        try? FileManager.default.moveItem(at: queue, to: broken)
        return nil
    }

    func save(_ q: Queue) {
        guard let data = try? JSONEncoder().encode(q) else { return }
        write(data, queue)
    }

    func loadCheckpoint(_ id: UUID) -> NightCheckpoint? {
        (try? Data(contentsOf: checkpoint(id))).flatMap { try? JSONDecoder().decode(NightCheckpoint.self, from: $0) }
    }
    func save(_ c: NightCheckpoint, for id: UUID) {
        guard let data = try? JSONEncoder().encode(c) else { return }
        write(data, checkpoint(id))
    }
    func removeCheckpoint(_ id: UUID) { try? FileManager.default.removeItem(at: checkpoint(id)) }

    /// Zwischenstände ohne offene Aufgabe löschen (OSKAR endete z. B. mitten im Löschen). Erst die Dateien auflisten, dann
    /// die Liste lesen: Jede Aufgabe steht schon in der Liste, bevor es einen Stand von ihr gibt – auch bei zwei Kopien.
    func sweepCheckpoints() {
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("stand-") && $0.hasSuffix(".json") }
        guard !found.isEmpty, let data = try? Data(contentsOf: queue), let q = try? JSONDecoder().decode(Queue.self, from: data) else { return }
        let keep = Set(q.tasks.filter(\.isOpen).map { checkpoint($0.id).lastPathComponent })
        for name in found where !keep.contains(name) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
    }

    private func write(_ data: Data, _ url: URL) {
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }

    /// Nur ein OSKAR arbeitet die Liste ab, auch wenn zwei Kopien laufen. Das System gibt die Sperre bei jedem Ende frei,
    /// auch nach einem Absturz. O_CLOEXEC: Von OSKAR gestartete Stimm-Server dürfen sie nicht erben.
    func acquireLock() -> Int32? {
        let fd = open(dir.appendingPathComponent("sperre").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        close(fd)
        return nil
    }

    var queueStamp: Date? {
        (try? FileManager.default.attributesOfItem(atPath: queue.path))?[.modificationDate] as? Date
    }
}

// MARK: - Nachtschicht

@MainActor
@Observable
final class NightShift {
    static let shared = NightShift()

    private(set) var tasks: [NightTask] = []
    private(set) var ledger = NightLedger()
    /// Kurze Lage für die Ansicht („Arbeitet an …“, „Pausiert – …“).
    private(set) var status = ""

    /// Spricht, hört oder denkt OSKAR gerade im Vordergrund? Setzt die App.
    @ObservationIgnored var isForegroundBusy: () -> Bool = { false }

    @ObservationIgnored private let files: NightFiles
    @ObservationIgnored private var stamp: Date?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lock: Int32?
    /// Die eine Schleife, die alles abarbeitet.
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// Gerade bearbeitete Aufgabe (zum Anhalten).
    @ObservationIgnored private var current: (id: UUID, job: Task<NightOutcome, Never>)?
    @ObservationIgnored private var lastContact = Date.distantPast
    @ObservationIgnored private var awake = NightAwake()

    private static let missedKey = "nightShiftMissedReported"
    private static let maxOpen = 20

    init(files: NightFiles = NightFiles()) { self.files = files }

    // MARK: Einstieg

    /// Einmal beim App-Start: Liste laden, Unterbrochenes wieder einreihen, Schleife starten.
    func start() {
        guard !started else { return }
        started = true
        lastContact = Date()
        load()
        let files = files
        Task.detached(priority: .utility) { files.sweepCheckpoints() }
        kick()
    }

    /// Bei jeder Eingabe an OSKAR rufen – die Nachtschicht macht dann Platz.
    func noteUserActivity() { lastContact = Date() }

    static func match(_ text: String) -> NightRequest? { NightParser.match(text) }

    /// Erkennt und erledigt einen Nachtschicht-Befehl. Liefert die Antwort oder nil, wenn der Satz etwas anderes meint.
    /// `previous`: vorige Nutzeranfrage – darauf bezieht sich ein bloßes „kümmer dich heute Nacht drum“.
    func handle(_ text: String, previous: String? = nil) -> String? {
        guard let request = Self.match(text) else { return nil }
        start()
        noteUserActivity()
        let en = Self.english
        switch request {
        case .enqueue(let task, let now):
            return enqueue(task, now: now)
        case .needsTask(let now):
            let prev = previous?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if prev.split(whereSeparator: \.isWhitespace).count >= 3, Self.match(prev) == nil { return enqueue(prev, now: now) }
            return en ? "What exactly should I work on? Say it in one sentence, like “work overnight on …”."
                      : "Worum genau soll ich mich kümmern? Sag es in einem Satz, zum Beispiel: „Kümmer dich heute Nacht um …“."
        case .startNow:
            guard tasks.contains(where: \.isOpen) else { return en ? "There's nothing on the night shift list." : "Auf der Nachtschicht-Liste steht gerade nichts." }
            guard Self.hasKey else { return Self.missingKeyText(en) }
            startNow()
            return en ? "Okay, I'm starting now and working in the background." : "Gut, ich fange jetzt an und arbeite im Hintergrund."
        case .stop:
            stopAll()
            return en ? "Stopped. The tasks stay on the list." : "Angehalten. Die Aufgaben bleiben auf der Liste."
        case .report:
            guard mayReport else { return en ? "I'll tell you once I know it's you." : "Das sage ich dir, sobald ich sicher bin, dass du es bist." }
            return report(all: true, now: Date()) ?? (en ? "Nothing new from the night shift." : "Von der Nachtschicht gibt es nichts Neues.")
        }
    }

    /// Reiht eine ausdrücklich gewünschte Aufgabe ein und liefert die Bestätigung zum Vorlesen.
    @discardableResult
    func enqueue(_ text: String, now: Bool = false) -> String {
        start()
        reloadIfChanged()
        let en = Self.english
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        guard !text.isEmpty else { return en ? "What should I work on?" : "Worum soll ich mich kümmern?" }
        let name = NightReport.title(text)
        if tasks.contains(where: { $0.isOpen && $0.text.lowercased() == text.lowercased() }) {
            return en ? "“\(name)” is already on the list." : "„\(name)“ steht schon auf der Liste."
        }
        guard tasks.filter(\.isOpen).count < Self.maxOpen else {
            return en ? "The night shift list is full." : "Die Nachtschicht-Liste ist voll – lösch erst etwas."
        }
        var task = NightTask(text: text)
        task.runNow = now
        tasks.append(task)
        save()
        kick()

        guard Self.hasKey else {
            return (en ? "I noted “\(name)”. " : "„\(name)“ habe ich notiert. ") + Self.missingKeyText(en)
        }
        var out: String
        if now { out = en ? "I'm on it in the background: “\(name)”." : "Ich mache mich im Hintergrund dran: „\(name)“." }
        else if !Prefs.nightShiftAuto { out = en ? "Noted: “\(name)”. Starting by itself is off, so tell me when to begin." : "Notiert: „\(name)“. Das automatische Anfangen ist aus – sag mir, wann ich loslegen soll." }
        else { out = en ? "I'll work on it tonight: “\(name)”. You'll hear from me in the morning." : "Ich kümmere mich heute Nacht darum: „\(name)“. Morgen früh sage ich dir, was dabei herauskam." }
        if Self.wantsAction(text) {
            out += en ? " On my own I only research and prepare. Sending, buying or deleting stays with you."
                      : " Allein recherchiere und entwerfe ich nur – abschicken, kaufen oder löschen bleibt bei dir."
        }
        #if os(iOS)
        out += en ? " Keep OSKAR open for that, in the background iOS stops me." : " Lass OSKAR dafür offen, im Hintergrund hält iOS mich an."
        #else
        if !now { out += en ? " The Mac has to stay awake for it." : " Der Mac muss dafür wach bleiben." }
        #endif
        return out
    }

    /// „Jetzt anfangen“: eine bestimmte oder alle offenen Aufgaben, unabhängig von der Uhrzeit.
    func startNow(_ id: UUID? = nil) {
        reloadIfChanged()
        for i in tasks.indices where tasks[i].isOpen && (id == nil || tasks[i].id == id) {
            tasks[i].runNow = true
            tasks[i].held = false
            tasks[i].notBefore = nil
            tasks[i].parked = nil
            tasks[i].failures = 0
        }
        save()
        kick()
    }

    func hold(_ id: UUID) {
        update(id) { $0.held = true; $0.runNow = false; $0.note = "Angehalten" }
        if current?.id == id { current?.job.cancel() }
    }

    func stopAll() { for t in tasks where t.isOpen { hold(t.id) } }

    func resume(_ id: UUID) { update(id) { $0.held = false; $0.note = "" }; kick() }

    func remove(_ id: UUID) {
        if current?.id == id { current?.job.cancel() }
        reloadIfChanged()
        tasks.removeAll { $0.id == id }
        files.removeCheckpoint(id)
        save()
    }

    // MARK: Morgenbericht

    /// Genau einmal beim ersten Kontakt am Morgen: kurzer Text zum Vorlesen. nil, wenn nichts ansteht, noch Nacht ist
    /// oder womöglich jemand Unbekanntes da ist – dann bleibt der Bericht liegen.
    func consumeMorningReport(now: Date = Date()) -> String? {
        guard started, mayReport else { return nil }
        reloadIfChanged()
        return report(all: false, now: now)
    }

    private func report(all: Bool, now: Date) -> String? {
        let minute = NightWindow.minute(of: now)
        let night = NightWindow.contains(minute, start: Prefs.nightShiftStart, end: Prefs.nightShiftEnd)
        // In der Nacht nur auf Nachfrage – es sei denn, es wurde ohnehin tagsüber bzw. sofort gestartet
        let finished = tasks.filter { !$0.isOpen && !$0.reported && (all || !night || $0.runNow) }
        var waiting: [NightTask] = []
        if !night, let w = NightWindow.last(before: now, start: Prefs.nightShiftStart, end: Prefs.nightShiftEnd), Prefs.nightShiftAuto {
            let key = NightWindow.key(w.start)
            if all || UserDefaults.standard.string(forKey: Self.missedKey) != key {
                waiting = tasks.filter { $0.isOpen && !$0.held && !$0.runNow && $0.created < w.end.addingTimeInterval(-1800) }.map { t in
                    var t = t
                    if t.note.isEmpty { t.note = Self.sleptText }
                    return t
                }
                if !waiting.isEmpty { UserDefaults.standard.set(key, forKey: Self.missedKey) }
            }
        }
        guard let text = NightReport.text(finished: finished, waiting: waiting, english: Self.english,
                                          morning: !all && minute >= 4 * 60 && minute < 11 * 60) else { return nil }
        let ids = Set(finished.map(\.id))
        for i in tasks.indices where ids.contains(tasks[i].id) { tasks[i].reported = true }
        if !ids.isEmpty { save() }
        return text
    }

    private static var sleptText: String {
        #if os(iOS)
        "OSKAR war in der Nacht nicht geöffnet"
        #else
        "Der Mac hat vermutlich geschlafen oder OSKAR war nicht offen"
        #endif
    }

    /// Ist womöglich jemand Unbekanntes am Gerät? Dann nichts berichten.
    private var mayReport: Bool {
        #if os(macOS)
        guard Prefs.presenceOn else { return true }
        let p = PresenceWatch.shared
        if p.blocksHandsFree || p.state != .present { return false }
        if Date().timeIntervalSince(p.lastStrangerAt) < 300 { return false }
        #endif
        return true
    }

    // MARK: Schleife

    private func kick() {
        guard started, worker == nil, tasks.contains(where: \.isOpen) else { return }
        worker = Task { [weak self] in
            await self?.loop()
            guard let self else { return }
            self.worker = nil
            self.awake.release()
            self.status = ""
        }
    }

    private func loop() async {
        while tasks.contains(where: \.isOpen) {
            if lock == nil {
                lock = files.acquireLock()
                if lock != nil { recover() }
            }
            reloadIfChanged()
            if lock == nil {
                setStatus("Ein anderes geöffnetes OSKAR arbeitet die Liste ab")
            } else if let task = next() {
                let before = ledger
                await work(task)
                // Nichts verbraucht (kein Netz, Budget zu klein) → nicht sofort wieder von vorn
                if ledger != before { continue }
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// Nächste Aufgabe, die jetzt darf. Sonst Grund merken.
    private func next() -> NightTask? {
        let now = Date()
        if ledger.key != NightWindow.key(now) { ledger = NightLedger(key: NightWindow.key(now)); save() }
        var why = ""
        for task in tasks where task.isOpen && !task.held {
            if let t = task.notBefore, t > now { why = task.note; continue }
            if !task.runNow && !Prefs.nightShiftAuto { why = "Wartet auf „jetzt anfangen“"; continue }
            if ledger.tokens >= Prefs.nightTotalTokens || ledger.rounds >= Prefs.nightTotalRounds || task.parked == budgetMark {
                why = Self.nightBudgetText
                setNote(task.id, why)
                continue
            }
            switch gate(task).decision {
            case .go:
                return task
            case .pause(let reason):
                why = reason
                setNote(task.id, reason)
            case .stop(let reason):
                why = reason
                if reason == NightGate.noKey { setNote(task.id, reason) }
            }
        }
        setStatus(why)
        return nil
    }

    /// Diese Nacht mit diesen Grenzen – ändert sich eins davon, darf eine geparkte Aufgabe wieder.
    private var budgetMark: String {
        "\(ledger.key) \(Prefs.nightTotalTokens) \(Prefs.nightTotalRounds) \(Prefs.nightTaskTokens) \(Prefs.nightTaskRounds)"
    }

    private static let nightBudgetText = "Die Token-Grenze für diese Nacht ist erreicht"

    private func gate(_ task: NightTask) -> NightGate {
        var g = NightGate()
        let now = Date()
        g.runNow = task.runNow
        g.inWindow = Prefs.nightShiftAuto && NightWindow.contains(NightWindow.minute(of: now), start: Prefs.nightShiftStart, end: Prefs.nightShiftEnd)
        g.hasKey = Self.hasKey
        g.foregroundBusy = isForegroundBusy()
        g.sinceContact = now.timeIntervalSince(lastContact)
        #if os(macOS)
        g.systemIdle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        #else
        g.appActive = UIApplication.shared.applicationState == .active
        #endif
        return g
    }

    private func work(_ task: NightTask) async {
        let id = task.id
        update(id) { $0.state = .running; $0.note = "" }
        setStatus("Arbeitet an „\(NightReport.title(task.text))“")
        let files = files
        let checkpoint = await Task.detached { files.loadCheckpoint(id) }.value
            ?? NightCheckpoint.fresh(task: task.text, model: Prefs.nightFastModel ? Prefs.fastModel : Prefs.model)
        let runner = NightShiftRunner(environment: environment(for: id, model: checkpoint.model))
        let job = Task { await runner.run(task: task.text, from: checkpoint) }
        current = (id, job)
        // Während der Arbeit wach halten (nur am Strom) – alle 20 s neu prüfen, ob das noch gilt
        awake.refresh()
        let keeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { self?.awake.refreshIfWorking() }
            }
        }
        let outcome = await job.value
        keeper.cancel()
        awake.release()
        current = nil
        finish(id, outcome)
    }

    private func finish(_ id: UUID, _ outcome: NightOutcome) {
        reloadIfChanged()
        // Unterwegs gelöscht: Ein noch laufendes Werkzeug hat den Stand vielleicht gerade wieder geschrieben
        guard tasks.contains(where: { $0.id == id }) else { files.removeCheckpoint(id); return }
        func close(_ state: NightTask.State, _ result: NightResult?, _ note: String) {
            update(id) { $0.state = state; $0.result = result; $0.note = note; $0.finished = Date(); $0.reported = false }
            files.removeCheckpoint(id)
            prune()
        }
        switch outcome {
        case .finished(let r): close(.finished, r, "")
        case .failed(let why): close(.failed, nil, why)
        case .suspended(let why):
            update(id) { $0.state = .queued; if !$0.held { $0.note = why } }
        case .nightBudget:
            // Ein Rest kann noch da sein, reicht aber nicht für den nächsten Schritt → ruhen lassen, andere kommen dran
            let mark = budgetMark
            update(id) { $0.state = .queued; $0.note = Self.nightBudgetText; $0.parked = mark }
        case .restart:
            // Gespeicherter Stand passt nicht mehr (z. B. nach einem Update) → von vorn, der Verbrauch zählt weiter
            files.removeCheckpoint(id)
            update(id) { $0.state = .queued; $0.failures += 1 }
            if let t = tasks.first(where: { $0.id == id }), t.failures >= 3 { close(.failed, nil, "Claude nimmt die Anfrage nicht an.") }
        case .retry(let why):
            update(id) { t in
                t.state = .queued
                t.failures += 1
                t.note = why
                t.notBefore = Date().addingTimeInterval(min(3600, 300 * Double(t.failures)))
            }
            // Sofort-Aufgaben geben früher auf; nachts darf auch das WLAN mal stundenlang weg sein
            if let t = tasks.first(where: { $0.id == id }), t.failures >= (t.runNow ? 6 : 20) { close(.failed, nil, why) }
        }
    }

    /// Alles, was der Ablauf von außen braucht – Budget, Pausen, Verbrauch, Sperre.
    private func environment(for id: UUID, model: String) -> NightEnvironment {
        let tools = NightTools(task: tasks.first { $0.id == id }?.text ?? "")
        let files = files
        return NightEnvironment(
            send: { r in
                try await ClaudeClient(apiKey: Keychain.get("anthropicKey"), model: model, effort: "medium")
                    .send(system: r.system, messages: r.messages, tools: r.tools, outputSchema: r.schema,
                          maxTokens: r.maxTokens, toolChoiceNone: r.closing)
            },
            tool: { name, input, links in await tools.run(name, input, links: links) },
            step: { [weak self] in await self?.waitForStep(id) ?? .stop("Beendet") },
            budget: { [weak self] in
                guard let self, let t = self.tasks.first(where: { $0.id == id }) else { return NightBudget() }
                return NightBudget(taskTokens: Prefs.nightTaskTokens - t.tokens, taskRounds: Prefs.nightTaskRounds - t.rounds,
                                   nightTokens: Prefs.nightTotalTokens - self.ledger.tokens, nightRounds: Prefs.nightTotalRounds - self.ledger.rounds)
            },
            reserve: { [weak self] estimate in self?.update(id) { $0.inFlight = estimate } },
            settle: { [weak self] usage in self?.settle(id, usage) },
            isWebLocked: { [weak self] in self?.tasks.first { $0.id == id }?.webLocked ?? true },
            lockWeb: { [weak self] in self?.update(id) { $0.webLocked = true } },
            save: { [weak self] c in
                guard let self, self.tasks.contains(where: { $0.id == id }) else { return } // inzwischen gelöscht
                await Task.detached { files.save(c, for: id) }.value
                self.update(id) { $0.crashes = 0 } // eine Runde ist geschafft und gesichert
            })
    }

    /// Vor jedem Schritt: Darf es weitergehen? Pausiert, solange der Nutzer da ist, und hält den Mac dabei nicht wach.
    private func waitForStep(_ id: UUID) async -> NightGate.Decision {
        while !Task.isCancelled {
            guard let task = tasks.first(where: { $0.id == id }), !task.held else { return .stop("Angehalten") }
            switch gate(task).decision {
            case .go:
                awake.refresh()
                update(id) { $0.state = .running }
                setStatus("Arbeitet an „\(NightReport.title(task.text))“")
                await Task.yield()
                return .go
            case .pause(let why):
                awake.release()
                // Pausiert ist nicht „läuft“: Wird OSKAR jetzt beendet, war das kein Abbruch mitten in der Arbeit
                update(id) { $0.state = .queued }
                setStatus(why)
                try? await Task.sleep(for: .seconds(5))
            case .stop(let why):
                return .stop(why)
            }
        }
        return .stop("Angehalten")
    }

    private func settle(_ id: UUID, _ usage: NightUsage) {
        // Nichts verbraucht (keine Verbindung, abgelehnt) → zählt auch nicht als Runde
        guard usage.total > 0 else { update(id) { $0.inFlight = 0 }; return }
        reloadIfChanged()
        let key = NightWindow.key(Date())
        if ledger.key != key { ledger = NightLedger(key: key) }
        ledger.tokens += usage.total
        ledger.rounds += 1
        update(id) { t in
            t.tokens += usage.total
            t.cachedTokens += usage.cached
            t.rounds += 1
            t.inFlight = 0
        }
    }

    // MARK: Speichern

    private func load() {
        guard let q = files.loadQueue() else { return }
        tasks = q.tasks
        ledger = q.ledger
        stamp = files.queueStamp
    }

    /// Nach einem Neustart: Was „läuft“, wurde unterbrochen → wieder einreihen, die offene Anfrage als verbraucht zählen.
    /// Erst mit der Sperre in der Hand – sonst gehörte die laufende Aufgabe einem anderen OSKAR.
    private func recover() {
        reloadIfChanged()
        var changed = false
        for i in tasks.indices where tasks[i].state == .running {
            changed = true
            tasks[i].state = .queued
            tasks[i].crashes += 1
            tasks[i].tokens += tasks[i].inFlight
            ledger.tokens += tasks[i].inFlight
            if tasks[i].inFlight > 0 { tasks[i].rounds += 1; ledger.rounds += 1 }
            tasks[i].inFlight = 0
            tasks[i].note = "Wird fortgesetzt"
            if tasks[i].crashes >= 3 {
                tasks[i].state = .failed
                tasks[i].finished = Date()
                tasks[i].note = "OSKAR wurde dabei dreimal beendet – ich lasse es lieber."
                files.removeCheckpoint(tasks[i].id)
            }
        }
        if changed { save() }
    }

    /// Hat eine andere Kopie von OSKAR die Liste geändert? Dann deren Stand übernehmen.
    private func reloadIfChanged() {
        guard let now = files.queueStamp, now != stamp else { return }
        load()
    }

    private func save() {
        files.save(.init(tasks: tasks, ledger: ledger))
        stamp = files.queueStamp
    }

    private func update(_ id: UUID, _ change: (inout NightTask) -> Void) {
        reloadIfChanged()
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        var t = tasks[i]
        change(&t)
        guard t != tasks[i] else { return }
        tasks[i] = t
        save()
    }

    private func setNote(_ id: UUID, _ note: String) { update(id) { $0.note = note } }
    private func setStatus(_ s: String) { if status != s { status = s } }

    /// Nur die letzten 40 abgeschlossenen Aufgaben behalten (nichts Ungesagtes wegwerfen).
    private func prune() {
        let old = tasks.filter { !$0.isOpen && $0.reported }.sorted { ($0.finished ?? .distantPast) > ($1.finished ?? .distantPast) }.dropFirst(40)
        guard !old.isEmpty else { return }
        let ids = Set(old.map(\.id))
        tasks.removeAll { ids.contains($0.id) }
        save()
    }

    // MARK: Kleinkram

    static var hasKey: Bool { !Keychain.get("anthropicKey").isEmpty }
    private static var english: Bool { Prefs.language.hasPrefix("en") }

    private static func missingKeyText(_ en: Bool) -> String {
        en ? "But the night shift needs an Anthropic API key and there is none. Add it in the settings, until then nothing runs."
           : "Für die Nachtschicht brauche ich aber einen Anthropic-Key, und es ist keiner hinterlegt. Trag ihn in den Einstellungen ein – bis dahin passiert nichts."
    }

    /// Verlangt die Aufgabe etwas, das nachts bewusst nicht geht? (Nur für den Hinweis – verhindert wird es durch die Werkzeugliste.)
    nonisolated static func wantsAction(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(schick\w*|send\w*|verschick\w*|antworte\w*|kauf\w*|bestell\w*|buch(e|en|st)?\b|bezahl\w*|überweis\w*|lösch\w*|kündig\w*|trag\w* .*\bein\b|buy|order|book (me|a|the)|pay|delete|cancel|reply)"#,
                   options: .regularExpression) != nil
    }
}
