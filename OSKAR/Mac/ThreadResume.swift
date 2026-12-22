#if os(macOS)
import AppKit
import ApplicationServices
import Carbon

extension Prefs {
    /// Faden wieder aufnehmen: Nach einer längeren Abwesenheit sagt OSKAR in einem Satz, woran man zuletzt saß.
    static var threadResume: Bool {
        get { (UserDefaults.standard.object(forKey: "threadResume") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "threadResume") }
    }
}

// MARK: - Entscheiden (reine Funktionen)

/// Ein Blick auf das vordere Fenster: wann, welche App, welcher Titel, welche Datei.
struct FocusSample: Sendable, Equatable {
    var time: Date
    var app: String
    var bundle = ""
    var title: String
    var document = ""
}

/// Woran man saß: benanntes Dokument (oder nil = noch unbenannt) in einer App, und wie lange.
struct FocusThread: Sendable, Equatable {
    var app: String
    var label: String?
    var isFolder = false
    var seconds: TimeInterval
    var last: Date
}

/// Findet in den letzten Fenstern die eine Sache, an der wirklich gearbeitet wurde – und verschweigt alles, was
/// belanglos (Finder, Musik) oder heikel (Nachrichten, Bank, Gesundheit, privates Surfen) ist. Alles ohne Modell.
enum ThreadFinder {
    /// Vom Nutzer gesetzte Ausschlüsse (dieselben wie bei Rewind).
    struct Rules: Sendable {
        var excludedBundles: Set<String> = []
        /// Namen der ausgeschlossenen Apps, klein geschrieben (Rewind-Momente kennen nur den Namen).
        var excludedNames: Set<String> = []
        var excludedWords: [String] = []
    }

    enum Subject: Equatable { case named(String), folder(String), unnamed }

    /// Apps, die nie ein „Faden“ sind: Systemkram, Medien, Kalender …
    private static let trivialApps: Set<String> = [
        "oskar", "finder", "systemeinstellungen", "system settings", "system preferences", "dock", "loginwindow", "spotlight", "musik", "music",
        "spotify", "tv", "podcasts", "fotos", "photos", "rechner", "calculator", "uhr", "clock", "wetter", "weather", "kalender", "calendar",
        "erinnerungen", "reminders", "app store", "aktivitätsanzeige", "activity monitor", "karten", "maps", "steam", "vlc", "iina", "quicktime player",
        "kontrollzentrum", "control center", "mitteilungszentrale", "notification center", "bildschirmfoto", "screenshot", "launchpad", "wo ist?", "find my",
        "home", "archivierungsprogramm", "archive utility", "installationsprogramm", "installer",
    ]
    /// Apps, deren Fenstertitel Personen, Gespräche oder Persönliches verraten – werden nie erwähnt.
    private static let privateApps: Set<String> = [
        "mail", "nachrichten", "messages", "whatsapp", "telegram", "signal", "threema", "slack", "discord", "microsoft teams", "teams", "microsoft outlook",
        "outlook", "spark", "airmail", "thunderbird", "messenger", "facetime", "zoom", "zoom.us", "webex", "skype", "kontakte", "contacts",
        "chatgpt", "claude", "tagebuch", "journal", "day one", "1password", "1password 7", "bitwarden", "keepassxc", "dashlane", "lastpass", "enpass",
        "passwörter", "passwords", "schlüsselbundverwaltung", "keychain access", "moneymoney", "starmoney", "banking 4", "outbank", "finanzguru",
        "gesundheit", "health", "tor browser", "proton mail", "proton pass", "superhuman", "mimestream", "beeper", "element",
    ]
    private static let browsers: Set<String> = [
        "safari", "safari technology preview", "google chrome", "chrome", "firefox", "mozilla firefox", "microsoft edge", "edge", "arc", "brave browser", "brave",
        "opera", "vivaldi", "orion", "chromium", "duckduckgo", "zen", "zen browser", "dia",
    ]
    /// Im Titel stehen Befehle (womöglich mit Zugangsdaten) – hier zählt höchstens der Ordner.
    private static let terminals: Set<String> = ["terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "wezterm", "termius", "hyper"]

    static func isBrowser(_ app: String) -> Bool { browsers.contains(app.lowercased()) }

    /// Privates Surfen – unabhängig davon, welche Wörter der Nutzer bei Rewind eingestellt hat.
    static let privateBrowsing = #"(?i)privates? (surfen|browsen|fenster|browsing|window)|privater (modus|tab)|inkognito|incognito|inprivate"#

    private static let sensitive = privateBrowsing
        + #"|\b(online-?)?bank(ing|konto|verbindung)?\b|sparkasse|volksbank|raiffeisen|comdirect|\bing-?diba\b|\bdkb\b|\bn26\b|paypal|klarna|\bdepot\b|\bkonto(stand|auszug|auszüge|nummer|s)?\b|\biban\b|kreditkarte|credit card|\bschulden|insolvenz|\bgehalt|salary|payslip|\blohn(abrechnung|zettel)?\b|steuerbescheid"#
        + #"|passwor[dt]|passwörter|kennwort|passphrase|\bpasskeys?\b|zugangsdaten|credentials?\b|\bsecrets?\b|\btokens?\b|api[ _-]?key|private key|\.env\b|\.pem\b|\.p12\b|\b(login|log ?in|sign ?in|anmelden|anmeldung|2fa|verification code|bestätigungscode)\b"#
        + #"|\barzt|ärzt(e|in|lich)|\bdiagnos|\bbefund|krankenkasse|krankschreib|krankmeld|\bklinik|\bklinikum|krankenhaus|\bpatient|\bmedical\b|\btherap|psych(o|i)|depress|\bkrebs|\bcancer\b|\bhiv\b|schwanger|pregnan|abtreib|abortion|\bsucht|\bsymptom"#
        + #"|\banwalt|rechtsanw|\blawyer\b|scheidung|divorce|\bkündigung|\btestament\b|strafanzeige|\btagebuch|\bdiary\b"#
        + #"|\btinder\b|bumble|parship|grindr|\bdating\b|\bporn|\bsex|\bxxx\b|onlyfans|casino|sportwett"#
        + #"|\bgmail\b|posteingang|\binbox\b|web\.?mail|whatsapp|messenger|outlook|telegram|\bslack\b|discord|\bchatgpt\b|\bclaude\b|\bvertraulich|confidential|\bprivat(e)?\b"#

    /// E-Mail-Adressen, lange Nummern (Konto, Karte, Telefon) und lange Zeichenketten (Schlüssel) liest niemand vor.
    private static let identifying = #"[\w.+-]+@[\w-]+\.\w|(\d[ -]?){9,}|(?=[A-Za-z0-9_+/=-]*\d)(?=[A-Za-z0-9_+/=-]*[A-Za-z])[A-Za-z0-9_+/=-]{24,}"#

    private static let leisure = #"(?i)youtube|netflix|twitch|prime video|disney\+|\bspotify\b|instagram|tiktok|facebook|reddit|\bx\.com\b|mediathek|\bdazn\b"#
    private static let emptyTitles: Set<String> = [
        "", "neuer tab", "new tab", "startseite", "start page", "google", "leeres fenster", "über blank", "about:blank", "willkommen", "welcome",
        "favoriten", "fenster", "window", "öffnen", "open", "sichern", "save", "einstellungen", "settings", "preferences",
    ]
    private static let untitled = #"(?i)^(ohne titel|unbenannt|untitled|neues dokument|dokument ?\d*|document ?\d*|mappe ?\d*|book ?\d*|präsentation ?\d*|presentation ?\d*)( ?\d+)?$"#

    static func matches(_ pattern: String, _ s: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    /// Darf über dieses Fenster überhaupt gesprochen werden?
    static func mayMention(_ s: FocusSample, _ rules: Rules) -> Bool {
        let app = s.app.lowercased()
        guard !app.isEmpty, !trivialApps.contains(app), !privateApps.contains(app), !rules.excludedNames.contains(app) else { return false }
        if !s.bundle.isEmpty, rules.excludedBundles.contains(s.bundle) { return false }
        let all = s.title + "\n" + s.document
        if rules.excludedWords.contains(where: { !$0.isEmpty && all.localizedCaseInsensitiveContains($0) }) { return false }
        return !matches("(?i)" + sensitive, all) && !matches(identifying, s.title)
    }

    /// Teile eines Fenstertitels ohne App-Namen und Beiwerk („● “, „(3) “, „— Bearbeitet“, Chrome-Profil).
    static func titleParts(_ title: String, app: String) -> [String] {
        let t = title.replacingOccurrences(of: #"^[●•*\s]+|^\(\d+\+?\)\s*"#, with: "", options: .regularExpression)
        var parts = t.replacingOccurrences(of: #"\s+[–—|·]\s+|\s+-\s+"#, with: "\u{1}", options: .regularExpression)
            .split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let a = app.lowercased()
        // Alles hinter dem App-Namen ist das Profil („… - Google Chrome – Philipp“); steht er vorn, fällt nur er weg
        if let i = parts.firstIndex(where: { p in let l = p.lowercased(); return l == a || browsers.contains(l) }) {
            parts = i == 0 ? Array(parts.dropFirst()) : Array(parts[..<i])
        }
        return parts.filter { !matches(#"(?i)^(bearbeitet|edited|nicht gesichert|unsaved|schreibgeschützt|read-only|gesperrt|locked|kompatibilitätsmodus|compatibility mode|\d+\s?%|seite \d+.*|page \d+.*)$"#, $0) }
    }

    /// Wie das Dokument heißt – nil, wenn es nichts Nennenswertes ist.
    static func subject(_ s: FocusSample) -> Subject? {
        let app = s.app.lowercased()
        let parts = titleParts(s.title, app: s.app)
        if terminals.contains(app) {
            // Nur ein echter Projektordner, nicht das Benutzerverzeichnis
            let dir = s.document.split(separator: "/").map(String.init)
            guard dir.count >= 3, let last = dir.last else { return nil }
            return .folder(clip(last))
        }
        if !browsers.contains(app), !s.document.isEmpty, let last = s.document.split(separator: "/").last {
            let name = strippedExtension(String(last))
            if matches(untitled, name) { return .unnamed }
            if name.count >= 2 { return .named(clip(name)) }
        }
        let full = parts.joined(separator: " – ")
        if emptyTitles.contains(full.lowercased()) || full.lowercased() == app { return nil }
        if browsers.contains(app), matches(leisure, full) { return nil }
        if matches(untitled, full) { return browsers.contains(app) ? nil : .unnamed }
        let name = strippedExtension(parts.first ?? "")
        return name.count >= 3 ? .named(clip(name)) : nil
    }

    private static func strippedExtension(_ name: String) -> String {
        name.replacingOccurrences(of: #"(?i)\.(pages|numbers|key|docx?|xlsx?|pptx?|pdf|txt|rtfd?|md|od[tsp]|csv|psd|ai|indd|sketch|fig|tex)$"#, with: "", options: .regularExpression)
    }

    private static func clip(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "„", with: "")
        guard flat.count > 60 else { return flat }
        let cut = flat.prefix(60)
        return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]) + " …"
    }

    /// Die Sache, an der vor `end` am längsten gearbeitet wurde.
    /// - `minimum`: so viele Sekunden mindestens (echte Arbeit, kein kurzer Blick).
    /// - `recency`: so kurz vor `end` muss sie noch vorn gewesen sein.
    /// - `gapCap`: so lange zählt ein Blick höchstens, bis der nächste kommt.
    static func dominant(_ samples: [FocusSample], until end: Date, rules: Rules, minimum: TimeInterval = 240,
                         window: TimeInterval = 45 * 60, recency: TimeInterval = 600, gapCap: TimeInterval = 300) -> FocusThread? {
        let s = samples.filter { $0.time <= end && $0.time >= end.addingTimeInterval(-window) }.sorted { $0.time < $1.time }
        var exact: [String: FocusThread] = [:], shared: [String: FocusThread] = [:]
        func add(_ key: String, _ t: FocusThread, to d: inout [String: FocusThread]) {
            var x = d[key] ?? t
            if d[key] != nil { x.seconds += t.seconds; x.last = t.last }
            d[key] = x
        }
        for (i, f) in s.enumerated() {
            // Der letzte Blick zählt höchstens eine Minute: Bis „weg“ feststeht, vergeht Leerlauf, der keine Arbeit war
            let next = i + 1 < s.count ? s[i + 1].time.timeIntervalSince(f.time) : min(60, end.timeIntervalSince(f.time))
            let seconds = min(gapCap, max(0, next))
            guard mayMention(f, rules), let what = subject(f) else { continue }
            var t = FocusThread(app: f.app, label: nil, seconds: seconds, last: f.time.addingTimeInterval(seconds))
            switch what {
            case .named(let n): t.label = n
            case .folder(let n): t.label = n; t.isFolder = true
            case .unnamed: break
            }
            add(f.app + "|" + (t.label ?? "").lowercased(), t, to: &exact)
            // Viele Dateien eines Projekts: das Gemeinsame im Titel („OSKAR — AppModel.swift“) zählt zusammen
            let parts = titleParts(f.title, app: f.app)
            if !t.isFolder, parts.count > 1 {
                for p in Set(parts) where p.count >= 3 && !matches(untitled, p) && !emptyTitles.contains(p.lowercased()) {
                    var u = t; u.label = clip(strippedExtension(p))
                    add(f.app + "|" + p.lowercased(), u, to: &shared)
                }
            }
        }
        func best(_ d: [String: FocusThread]) -> FocusThread? {
            d.values.filter { $0.seconds >= minimum && end.timeIntervalSince($0.last) <= recency }
                .max { ($0.seconds, $0.last, $1.label ?? "") < ($1.seconds, $1.last, $0.label ?? "") }
        }
        return best(exact) ?? best(shared)
    }

    /// Nur nach gut 5 Minuten bis 12 Stunden, höchstens alle 45 Minuten, dieselbe Sache frühestens nach 3 Stunden wieder.
    static func mayOffer(away: TimeInterval, sinceLastOffer: TimeInterval, sinceSameThread: TimeInterval) -> Bool {
        away >= 300 && away <= 12 * 3600 && sinceLastOffer >= 45 * 60 && sinceSameThread >= 3 * 3600
    }

    // MARK: Sätze

    /// „Du warst gerade bei „Rechnung Müller“ in Numbers.“ – nach längerer Zeit „Vorhin warst du …“.
    static func sentence(_ t: FocusThread, away: TimeInterval, english: Bool = false) -> String {
        let place = Self.place(t, english: english)
        if english { return away < 3600 ? "You were just working \(place)." : "Before you left, you were working \(place)." }
        return away < 3600 ? "Du warst gerade \(place)." : "Vorhin warst du \(place)."
    }

    /// Antwort auf „Wo war ich?“
    static func answer(_ t: FocusThread, english: Bool) -> String {
        let m = Int((t.seconds / 60).rounded())
        let place = Self.place(t, english: english)
        if english { return "You were working \(place)" + (m >= 3 ? ", for about \(m) minutes." : ".") }
        return "Du warst \(place)" + (m >= 3 ? ", etwa \(m) Minuten lang." : ".")
    }

    private static func place(_ t: FocusThread, english: Bool) -> String {
        let inApp = english ? "in \(t.app)" : (t.app == "Terminal" ? "im Terminal" : "in \(t.app)")
        guard let label = t.label else { return english ? "on an untitled document \(inApp)" : "an einem noch unbenannten Dokument \(inApp)" }
        if t.isFolder { return english ? "\(inApp), in the folder “\(label)”" : "\(inApp) im Ordner „\(label)“" }
        return english ? "on “\(label)” \(inApp)" : "bei „\(label)“ \(inApp)"
    }

    // MARK: „Wo war ich?“

    enum Language { case german, english }

    /// Fragt der Nutzer nur danach, woran er zuletzt saß? Mit Zeit- oder Ortsangabe („gestern um 15 Uhr“) ist es eine
    /// Rewind- oder Wissensfrage und geht ans Modell. Liefert die Sprache der Frage.
    static func asksWhereWasI(_ text: String) -> Language? {
        var t = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[^\p{L}\d' ]+"#, with: " ", options: .regularExpression)
        t = " " + t.split(separator: " ").joined(separator: " ") + " "
        t = t.replacingOccurrences(of: #"^ (hey |ok |okay |hallo |sag mal |so |also )*(oskar )?"#, with: " ", options: .regularExpression)
        for _ in 0..<2 {
            t = t.replacingOccurrences(of: #" (bitte|denn|nochmal|noch mal|noch|nur|eigentlich|gleich|oskar|please|again|just|now) "#, with: " ", options: .regularExpression)
        }
        t = t.trimmingCharacters(in: .whitespaces)
        let recent = "(gerade|eben|gerade eben|zuletzt|vorhin|vorher|grade)"
        let de = "^(wo war ich( \(recent))?( stehen ?geblieben| dran)?|wo bin ich( \(recent))?( stehen ?geblieben)|(woran|an was) (war|saß|hab|habe) ich( \(recent))?( dran| gearbeitet| gesessen)?|was (hab|habe) ich( \(recent)) gemacht|was wollte ich( \(recent)) machen|wobei war ich( \(recent))?)$"
        let en = #"^(where was i|where did i leave off|what was i (doing|working on)( before)?|where were we before i left)$"#
        if matches(de, t) { return .german }
        if matches(en, t) { return .english }
        return nil
    }
}

// MARK: - Beobachten und Anbieten

/// Den Faden wieder aufnehmen: Kommt die vertraute Person nach einer Pause zurück, nennt OSKAR in einem Satz, woran sie
/// saß; „Wo war ich?“ beantwortet er jederzeit. Grundlage ist Rewind – ist es aus, nur eine kleine Liste der letzten
/// Fenster im Arbeitsspeicher (nie auf der Platte). Beides wird hier auf dem Mac ausgewertet, ohne Modell und ohne Netz.
@MainActor
final class ThreadResume {
    static let shared = ThreadResume()
    private init() {}

    private var timer: Timer?
    private var log: [FocusSample] = []
    private var reading = false
    /// Letzte Abwesenheit – „Wo war ich?“ kurz nach dem Zurückkommen meint die Zeit davor.
    private var lastAbsence: (left: Date, back: Date)?
    private var offeredFor: Date?
    private var lastOffer = Date.distantPast
    private var offeredThreads: [String: Date] = [:]

    func start() {
        guard Prefs.threadResume, timer == nil else { return }
        // Alle 30 s ein Blick genügt: Es geht um Minuten, nicht um Sekunden
        let t = Timer(timeInterval: 30, repeats: true) { _ in Task { @MainActor in ThreadResume.shared.sample() } }
        t.tolerance = 8
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() { timer?.invalidate(); timer = nil; forget() }

    func restart() { stop(); start() }

    /// Gemerkte Fenster vergessen (Funktion aus, Rewind gelöscht).
    func forget() { log = [] }

    /// Vorderes Fenster notieren – nicht bei Leerlauf, Passwortfeld, pausiertem Rewind oder ausgeschlossener App.
    private func sample() {
        guard !reading, !RewindRecorder.shared.isPaused, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 120,
              let front = NSWorkspace.shared.frontmostApplication, front.activationPolicy == .regular else { return }
        let bundle = front.bundleIdentifier ?? "", app = front.localizedName ?? "", pid = front.processIdentifier
        guard !RewindRecorder.excluded(bundle) else { return }
        let words = Prefs.rewindExcludedWords
        reading = true
        Task {
            let (title, document) = await PointAX.offMain { PointAX.windowInfo(pid: pid) }
            self.reading = false
            // Titel mit Sperrwort oder privatem Fenster gar nicht erst merken
            guard self.timer != nil, !ThreadFinder.matches(ThreadFinder.privateBrowsing, title),
                  !words.contains(where: { !$0.isEmpty && title.localizedCaseInsensitiveContains($0) }) else { return }
            self.log.append(FocusSample(time: Date(), app: app, bundle: bundle, title: title, document: document))
            if self.log.count > 360 { self.log.removeFirst(self.log.count - 360) } // gut drei Stunden Arbeit
        }
    }

    /// Satz für das „Willkommen zurück“ – oder nil, wenn nichts zu sagen ist. Nur aufrufen, wenn die Rückkehr als
    /// vertraut gilt; ob vielleicht noch jemand anderes da ist, wird hier zusätzlich geprüft.
    func offer(leftAt since: Date) async -> String? {
        let now = Date(), away = now.timeIntervalSince(since)
        lastAbsence = (since, now)
        guard Prefs.threadResume, offeredFor != since, !someoneElseMayBeHere,
              ThreadFinder.mayOffer(away: away, sinceLastOffer: now.timeIntervalSince(lastOffer), sinceSameThread: .infinity),
              let t = await thread(until: since, minimum: 240) else { return nil }
        let key = t.app + "|" + (t.label ?? "")
        // Während der Suche ausgeschaltet? Dann bleibt es still
        guard Prefs.threadResume,
              ThreadFinder.mayOffer(away: away, sinceLastOffer: now.timeIntervalSince(lastOffer),
                                    sinceSameThread: offeredThreads[key].map { now.timeIntervalSince($0) } ?? .infinity),
              !someoneElseMayBeHere else { return nil }
        offeredFor = since
        lastOffer = now
        offeredThreads = offeredThreads.filter { now.timeIntervalSince($0.value) < 12 * 3600 }
        offeredThreads[key] = now
        return ThreadFinder.sentence(t, away: away)
    }

    /// Direkte Antwort auf „Wo war ich?“ / „Where was I?“; nil = andere Frage.
    func reply(to text: String) async -> String? {
        guard Prefs.threadResume, let language = ThreadFinder.asksWhereWasI(text) else { return nil }
        let english = language == .english
        if someoneElseMayBeHere {
            return english ? "I'll tell you once I'm sure it's you." : "Das sage ich dir, sobald ich sicher bin, dass du es bist."
        }
        // Eben erst zurück? Dann ist die Zeit vor dem Weggehen gemeint.
        let now = Date()
        let end = lastAbsence.flatMap { now.timeIntervalSince($0.back) < 600 ? $0.left : nil } ?? now
        guard let t = await thread(until: end, minimum: 45) else {
            return english ? "I don't have anything useful noted for that." : "Dazu habe ich mir nichts Brauchbares gemerkt."
        }
        return ThreadFinder.answer(t, english: english)
    }

    /// Prüfung eingerichtet, aber niemand sicher erkannt – oder eben erst saß jemand Unbekanntes hier.
    private var someoneElseMayBeHere: Bool {
        let p = PresenceWatch.shared
        return p.blocksHandsFree || Date().timeIntervalSince(p.lastStrangerAt) < 600
    }

    private func thread(until end: Date, minimum: TimeInterval) async -> FocusThread? {
        // Bis „weg“ feststand, verging schon die eingestellte Leerlaufzeit – so viel weiter zurück schauen
        let idle = Prefs.presenceOn ? TimeInterval(Prefs.presenceAwaySeconds) : 0
        let bundles = Set(Prefs.rewindExcludedApps), words = Prefs.rewindExcludedWords
        let useRewind = Prefs.rewindOn, own = log
        return await Task.detached(priority: .userInitiated) {
            var rules = ThreadFinder.Rules(excludedBundles: bundles, excludedWords: words)
            for b in bundles {
                guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) else { continue }
                rules.excludedNames.insert(FileManager.default.displayName(atPath: u.path).lowercased().replacingOccurrences(of: ".app", with: ""))
                rules.excludedNames.insert(u.deletingPathExtension().lastPathComponent.lowercased())
            }
            let window = 45 * 60 + idle, start = end.addingTimeInterval(-window)
            var samples: [FocusSample] = []
            if useRewind {
                let days = Calendar.current.isDate(start, inSameDayAs: end) ? [end] : [start, end]
                samples = days.flatMap { RewindStore.shared.frames(on: $0) }.filter { $0.time >= start && $0.time <= end }
                    .map { FocusSample(time: $0.time, app: $0.app, title: $0.title, document: $0.document) }
            }
            // Rewind aus (oder ohne Erlaubnis für Bildschirmaufnahme): die eigene kleine Liste
            let fromRewind = !samples.isEmpty
            if !fromRewind { samples = own }
            return ThreadFinder.dominant(samples, until: end, rules: rules, minimum: minimum, window: window,
                                         recency: 600 + idle, gapCap: fromRewind ? 300 : 60)
        }.value
    }
}
#endif
