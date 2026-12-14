#if os(macOS)
import Foundation
import CoreGraphics

/// OSKARs eigene Tastatur- und Mauseingaben (Mac-Steuerung, WhatsApp) – damit die Anwesenheit sie nicht für
/// Eingaben des Nutzers hält.
///
/// Warum nötig: Ereignisse, die mit `post(tap: .cghidEventTap)` verschickt werden, landen im HID-System wie echte
/// Tastatur- und Mauseingaben. Sie setzen deshalb auch die HID-Leerlaufzeit zurück (davon leben „Maus-Wackler“, die
/// den Ruhezustand verhindern) – `.hidSystemState` allein filtert sie also nicht heraus. OSKAR merkt sich darum,
/// wann es selbst etwas gepostet hat, und `PresenceWatch` ignoriert Leerlauf-Neustarts in diesem Zeitfenster.
enum SyntheticInput {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: Date?

    /// Vor jedem eigenen Ereignis aufrufen (Thread-sicher, von überall).
    static func note() {
        lock.lock(); last = Date(); lock.unlock()
    }

    /// Zeitpunkt der letzten eigenen Eingabe.
    static var lastPosted: Date? {
        lock.lock(); defer { lock.unlock() }; return last
    }
}

extension CGEvent {
    /// Wie `post(tap:)`, aber als OSKARs eigene Eingabe vermerkt (zählt nicht als Anwesenheit).
    func postFromOSKAR(tap: CGEventTapLocation = .cghidEventTap) {
        SyntheticInput.note()
        post(tap: tap)
    }
}
#endif
