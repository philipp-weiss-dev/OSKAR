<div align="center">

# OSKAR

**Orchestrated System for Knowledge, Automation & Reasoning**

Ein persönlicher KI-Assistent für iPhone, iPad und Mac – nativ in SwiftUI, mit Stimme, Morgenbriefing,
Weckern, die prüfen, ob du wirklich aufgestanden bist, und einem lebendigen 3D-Schwarm als Gesicht.

[![CI](https://github.com/Blumenkohl6/OSKAR/actions/workflows/ci.yml/badge.svg)](https://github.com/Blumenkohl6/OSKAR/actions/workflows/ci.yml)
![Platforms](https://img.shields.io/badge/platforms-iOS%2018%20·%20iPadOS%2018%20·%20macOS%2015-blue)
![Swift](https://img.shields.io/badge/Swift-5-orange)
[![License: PolyForm Noncommercial](https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0-lightgrey)](LICENSE.md)

</div>

> **English summary:** OSKAR is a native SwiftUI personal assistant for iPhone, iPad and Mac. It routes between
> Apple Intelligence (on-device), the KIT KI-Toolbox and Claude, speaks with an offline German voice (Thorsten/Piper),
> runs a morning briefing with alarms (AlarmKit on iOS, its own on the Mac) and a "SafeWake" get-up check, controls Spotify and other apps,
> has its own browser, and supports silent speech (lip reading) – trained phrases, English free reading fully
> on-device (Auto-AVSR → Core ML) and German via a local MultiVSR server. UI and docs are German.
> Source-available under the PolyForm Noncommercial License 1.0.0.

---

## Inhalt

- [Funktionen](#funktionen)
- [Schnellstart](#schnellstart)
- [Optionale Komponenten](#optionale-komponenten)
- [Aufbau](#aufbau)
- [Datenschutz & Schlüssel](#datenschutz--schlüssel)
- [Grenzen der Plattformen](#grenzen-der-plattformen)
- [Lizenz](#lizenz)

## Funktionen

| Bereich | Was OSKAR kann |
|---|---|
| **Drei Gehirne** | Apple Intelligence (auf dem Gerät, offline; am Mac wahlweise Qwen3.5 4B), KIT KI-Toolbox (OpenAI-kompatibel) und Claude. „Automatisch“ probiert lokal → KIT → Claude und springt bei Ausfall weiter. Alle teilen dieselben Werkzeuge. |
| **Stimme** | Spracherkennung auf dem Gerät, auf Wunsch freihändig mit „Hey Oskar“ (Einstellungen → Zuhören per Sprache, ab macOS/iOS 26). Mit angelernten **bekannten Stimmen** blendet OSKAR andere Stimmen aus und hört auf Wunsch nur auf diese. Antworten mit der Offline-Stimme **Thorsten** (Piper via sherpa-onnx) oder Apple-Stimmen. Satzweises Streaming, Aussprache-Wörterbuch mit Lautschrift (`[IPA]`), korrekte Daten, Uhrzeiten und Abkürzungen. Spricht weiter, wenn er eine andere App öffnet. |
| **Schwarm** | 3D-Partikelschwarm als Gesicht: reagiert auf Zuhören, Denken, Sprechen, Emotionen – und auf Musik (Stimmungsmix der Emotionen, im Takt des Songs). |
| **Tafel** | Erklärt OSKAR etwas, wird der Schwarm zur Tafel: Er öffnet sich zu einem Ring, und ein Trupp Partikel schreibt Formeln, Rechenwege, Graphen mit Tangenten und Flächen, Skizzen, Kristallgitter, Balken und Abläufe genau dann an, wenn er darüber spricht („Erklär mir an der Tafel die pq-Formel“). „Tafel weg“, „Wisch die Tafel“ und „Zeig die Tafel nochmal“ gehen sofort. Abschaltbar unter Erlebnis; mit dem lokalen Modell nicht verfügbar. |
| **Werke** | Auf Zuruf baut OSKAR Mini-Apps und Bilder zum Anfassen („Bau mir eine App, um die Urlaubskosten aufzuteilen“): Der Schwarm baut an der echten Oberfläche mit: Kleine Trupps streichen über jedes Teil, und hinter ihnen steht es da. Danach bleibt er Teil des Werks: Er sitzt darin und zeigt dessen wichtigsten Wert als Ring, Füllstand, Balken, Linie oder Kugel. Jedes Werk bekommt Aufbau und Farbton passend zur Sache. OSKAR probiert es selbst aus, prüft Kontrast, Größen, Beschriftung, Tastaturbedienung und die schmale Ansicht, repariert Fehler und stellt es vor. Änderungen per Sprache, jede rückgängig zu machen; Werke und ihre Daten bleiben gespeichert. Sie laufen abgeschottet, ohne Internet und ohne Zugriff auf Dateien. Braucht KIT oder Claude. |
| **Morning Briefing** | Mehrere Wecker und Timer – auf iPhone und iPad über AlarmKit, auf dem Mac klingelt OSKAR selbst (Uhrzeit, Datum, Wiederholung, Klingelton pro Runde). Danach erzählt OSKAR Termine („in 40 Minuten“), wann du losmusst, Wetter mit Kleidungstipp, Erinnerungen – mit Faktenprüfung gegen Halluzinationen – und startet Musik (passend zum Tag oder fester Song/Playlist). |
| **SafeWake** | Prüft pro Wecker nach einstellbarer Zeit Schritte, Gehen, Entsperren, Ladekabel und Handylage. Nicht aufgestanden → Nachwecker. Aufgestanden → Mitteilung. Signale einzeln abschaltbar. Auf dem Mac zählt, ob du Tastatur oder Maus benutzt. |
| **Sprachsteuerung** | Wecker anlegen, ändern, löschen, SafeWake schalten, Nachwecker stoppen, Musik steuern – mit schnellen Direktwegen ohne Modellaufruf. |
| **Apps & Orte** | Orte in der Nähe suchen (MapKit) und auf der Karte zeigen, Navigation (Apple Karten, Google Maps, Waze), WhatsApp, Telefon, Uber … Welche App für welche Aktion genutzt wird, ist einstellbar. |
| **Browser** | Eigener, bildschirmfüllender Browser, den OSKAR selbst bedienen kann, wenn eine Aufgabe es braucht. |
| **Dateien** | OSKAR liest PDF (auch gescannt), Word, Excel, PowerPoint, OpenDocument, EPUB, ZIP, Bilder und Aufnahmen, auch direkt aus seinem Browser. Am Mac erstellt er PDF, Word, Excel, PowerPoint, Bilder und Textformate, mit gesetzten Formeln; Standardordner ist Downloads, überschrieben wird nie. |
| **Spotify** | Suche, Wiedergabe (auch eigene Playlists: „spiele meine Playlist Sommer“) und Steuerung über Web-API und iOS-SDK, auch aus dem Sperrbildschirm nach dem Briefing. |
| **Persönlichkeit** | Charakter, Ton und Wissen über dich frei einstellbar; Gedächtnis für Fakten. Profil inkl. Schlüssel verschlüsselt exportieren/importieren. |
| **Geschmack** | OSKAR lernt aus Gesprächen und gehörter Musik (Hörprotokoll, auf Wunsch Spotify-Favoriten), was du magst, und beantwortet offene Fragen passend dazu („Was soll ich hören?“, „Was koche ich heute?“). Einsehbar, einzeln löschbar und abschaltbar unter Erlebnis → Geschmack. |
| **Lautlos sprechen** | Lippenlesen über die Frontkamera ([SilentSpeechKit](Packages/SilentSpeechKit)): eigene Sätze anlernen, **freies englisches Lippenlesen komplett auf dem Gerät** oder Deutsch über einen lokalen Server. |
| **Mac** | Vollbild und Computersteuerung: OSKAR bedient jede App selbstständig – Fenster über die Bedienungshilfen lesen und bedienen, Menüs, Apple Notizen durchsuchen/lesen/anlegen, AppleScript, Kurzbefehle, notfalls Screenshot und Klicks. In den Einstellungen freizuschalten. |
| **Telefonieren (Mac)** | OSKAR ruft selbst an und führt das Gespräch, z. B. für einen Arzttermin: über die Telefon-App des Macs und das iPhone, mit Blick in den Kalender. Er stellt sich als KI vor, liest den Termin zur Bestätigung vor und trägt ihn erst dann ein. Mitlesen, Rückfragen beantworten, übernehmen und auflegen geht jederzeit. Braucht ein virtuelles Audiogerät ([BlackHole 2ch](https://existential.audio/blackhole/)). |

## Schnellstart

**Voraussetzungen:** Xcode 26, iOS/iPadOS 18+ bzw. macOS 15+. AlarmKit und Apple Intelligence brauchen iOS 26. Für das eingebaute MLX einmalig Apples Metal Toolchain laden: `xcodebuild -downloadComponent MetalToolchain`.

```bash
git clone https://github.com/Blumenkohl6/OSKAR.git
cd OSKAR
./Tools/fetch-thorsten.sh        # Offline-Stimme + sherpa-onnx nach Vendor/ (~270 MB)
open OSKAR.xcodeproj
```

1. Unter *Signing & Capabilities* dein eigenes Team und eine eigene Bundle-ID wählen.
2. Ziel wählen (iPhone, iPad oder „My Mac“) → **Run**.
3. In den Einstellungen mindestens ein Gehirn einrichten (Apple Intelligence braucht nichts; für KIT oder Claude den API-Schlüssel eintragen).

> Liegt das Projekt in einem iCloud-synchronisierten Ordner, baue nicht mit `-derivedDataPath` in den Projektordner –
> codesign scheitert sonst an iCloud-Dateiattributen.

## Optionale Komponenten

Große Modelle und Fremdcode liegen nicht im Repository (`Vendor/`, `OSKAR/Resources/LipReading/` sind ignoriert).

| Komponente | Einrichtung | Lizenz der Komponente |
|---|---|---|
| Stimme Thorsten + sherpa-onnx | `./Tools/fetch-thorsten.sh` | CC0 / Apache-2.0 |
| Englisches Lippenlesen (Auto-AVSR, auf dem Gerät) | Siehe [Tools/avsr](Tools/avsr/README.md) – erzeugt die Core-ML-Modelle, Xcode bündelt sie automatisch | Code Apache-2.0, Gewichte auf LRS3 trainiert → **nur Forschung/privat** |
| Deutsches Lippenlesen (MultiVSR, auf dem Mac) | Siehe [Tools/lipserver](Tools/lipserver/server.py) | ohne Lizenz veröffentlicht → **nur privat** |
| Bekannte Stimmen (WeSpeaker ResNet34-LM, über sherpa-onnx) | `./Tools/fetch-speaker-id.sh` (~27 MB, nach `fetch-thorsten.sh`) | Code Apache-2.0, Gewichte CC BY 4.0 (auf VoxCeleb trainiert) |
| Spotify | Client-ID von developer.spotify.com in den Einstellungen | – |

Ohne diese Komponenten baut und läuft die App; die jeweilige Funktion ist dann ausgeblendet bzw. als „fehlt“ markiert.

## Aufbau

```
OSKAR/
├─ Agent/       Routing zwischen den Gehirnen, Werkzeuge (ToolBox), Claude-/KIT-/Apple-Clients
├─ Board/       Tafel im Schwarm: Anweisungen des Modells, Formelsatz, Graphen und Skizzen, Selbsttest
├─ Creations/   Werke: Bauplan vom Modell, Baukasten, abgeschottete Web-Ansicht, Bühne mit Selbsttest, Ablage
├─ App/         AppModel, Einstellungen, Persönlichkeit, Gedächtnis, Profil-Export
├─ Browser/     eigener Browser (WebKit), den der Agent bedienen kann
├─ Files/       Dateien lesen und erstellen (PDF, Office, Formeln)
├─ Mac/         Computersteuerung auf macOS
├─ SafeWake/    Wecker (AlarmKit, eigener Mac-Wecker), Briefing, Aufstehkontrolle, Sprach-Direktwege
├─ Services/    Kalender, Wetter, Orte & Apps, Spotify, Musikbefehle
├─ Swarm/       3D-Schwarm, Emotionen, Musikstimmung
├─ UI/          Hauptansicht und Einstellungen
└─ Voice/       Spracheingabe, Thorsten/Apple-Ausgabe, Aussprache, Hintergrund-Sprechen
Packages/SilentSpeechKit/   eigenständige Lippenlese-Bibliothek (Swift Package, mit Tests)
Tools/          Skripte: Stimme laden, Wecktöne, App-Icon, Lippenlese-Server, Modellkonvertierung
```

## Datenschutz & Schlüssel

- API-Schlüssel und Zugangsdaten liegen ausschließlich im **Schlüsselbund** des Geräts – nie im Code oder in den Einstellungen.
- Spracherkennung, Thorsten, Lippenlesen auf dem Gerät und Apple Intelligence laufen **offline**.
- Für **bekannte Stimmen** speichert OSKAR nur einen Stimmabdruck auf dem Gerät, keine Aufnahme; er ist nicht Teil des Profil-Exports. „Nur auf bekannte Stimmen hören“ ist kein Schloss: Eine Aufnahme oder gute Nachahmung kann durchkommen.
- Anfragen an KIT oder Claude gehen nur an den jeweils gewählten Dienst.
- Sicherheitsprobleme bitte vertraulich melden: siehe [SECURITY.md](SECURITY.md).

## Grenzen der Plattformen

- **iPhone/iPad** können fremde Apps nicht „wie ein Mensch“ bedienen; OSKAR nutzt dort Systemdaten, URL-Schemata und App Intents. Volle Bedienung gibt es nur auf dem Mac.
- **AlarmKit** gibt es nur auf iOS 26. Auf dem Mac klingelt OSKAR selbst. Dafür muss OSKAR geöffnet und der Mac wach sein (offen, am Netzteil): Eine App kann einen schlafenden Mac nicht aufwecken. Ist OSKAR geschlossen, kommt nur eine Mitteilung mit Ton.
- **Apple Intelligence** ist ein kleines Modell: gut für Termine, Wetter, Musik und Briefing, schwächer bei langen Gesprächen. OSKAR hilft ihm nach (`LocalTuning.swift`): wenige Werkzeuge je Anfrage, Datum und Uhrzeit rechnet die App, und ohne echten Werkzeugaufruf gilt nichts als erledigt.
- **Qwen3.5 4B** (Mac, ab macOS 27, Apple-Chip) lässt sich in den Einstellungen unter „Gehirn“ laden (3,1 GB) und statt Apple Intelligence wählen. Es läuft über MLX (`LocalBrain.swift`) und braucht rund 3 GB Arbeitsspeicher.
- **Lippenlesen** ist experimentell: frontal, gut beleuchtet, deutlich artikulieren.

## Lizenz

OSKAR ist **source-available** unter der [PolyForm Noncommercial License 1.0.0](LICENSE.md): Nutzen, Ändern und
Weitergeben für nicht-kommerzielle Zwecke ist erlaubt, kommerzielle Nutzung nicht. Hinweise zu eingebundenen
Komponenten Dritter stehen in [NOTICE.md](NOTICE.md).

Beiträge sind willkommen – siehe [CONTRIBUTING.md](CONTRIBUTING.md).
