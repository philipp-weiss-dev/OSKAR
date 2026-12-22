# Mitschauen – OSKAR als physischer Copilot

Ziel: OSKAR schaut bei einer Tätigkeit zu – über eine Kamera in der echten Welt (Hausaufgaben, Backen, Aufbauen,
Reparieren) **oder digital auf dem eigenen Bildschirm** (Aufgaben im PDF, Programmieren, Tabellen, Lern-Apps) oder
beides zugleich – und meldet sich **nur dann**, wenn es etwas Sinnvolles zu sagen gibt: ein Schritt ist fertig, etwas
läuft schief, etwas ist gefährlich oder der Nutzer fragt. Wie ein guter Mensch, der danebensteht: aufmerksam,
aber nicht geschwätzig.

## 1. Leitidee: lokales Auge, kluger Blick

Ein Bild alle paar Sekunden an Claude zu schicken wäre teuer, langsam und meist sinnlos (90 % der Bilder zeigen
„nichts Neues“). Deshalb zwei Schichten – wie Mund und Kopf beim natürlichen Gespräch:

- **Auge (lokal, kostenlos, 2–5 Bilder/s):** Apple Vision auf dem Gerät erkennt *ob* etwas passiert –
  Bewegung, Hände im Bild, Szene hat sich verändert, Szene ist wieder ruhig. Daraus entstehen **Schlüsselmomente**.
- **Blick (Claude mit Bild, selten):** Nur an Schlüsselmomenten (und spätestens nach einer Höchstdauer) geht *ein*
  Bild an das Modell. Es beurteilt, *was* passiert ist, und sagt, wann es wieder schauen möchte.

„Je nach Aufgabe sinnvoll gewählt“ heißt damit: Die Frequenz ist nicht fest, sondern ergibt sich aus
(a) dem Aufgabenprofil, (b) dem, was das Auge sieht, und (c) dem Wunsch des Modells („in 2 Minuten nochmal“).

### Was ist ein Schlüsselmoment?

| Signal (lokal) | Bedeutung | Typisch bei |
|---|---|---|
| **Aktivität → Ruhe** (Hände waren aktiv, jetzt ≥ x s weg/ruhig) | ein Schritt ist vermutlich fertig | Backen: Zutat eingerührt; Hausaufgabe: Zeile fertig geschrieben |
| **Große Szenenänderung** (Feature-Print-Abstand über Schwelle) | etwas Neues liegt da | neues Arbeitsblatt, Blech aus dem Ofen |
| **Neuer Text auf dem Papier** (lokale Texterkennung findet neue Zeilen) | etwas wurde geschrieben | Hausaufgaben |
| **Langes Stillstehen mit Person im Bild** | festgefahren? | Grübeln über einer Aufgabe |
| **Niemand mehr im Bild** | Pause / weg | alle – nach einigen Minuten automatisch pausieren |
| **Nutzer sagt „schau mal“, „ist das richtig?“, „fertig“, „und jetzt?“** | sofort schauen | alle |
| **Höchstdauer erreicht** | Sicherheitsnetz, falls das Auge nichts merkt | alle |

Technik: `VNGenerateImageFeaturePrintRequest` (Szenenabstand), Pixel-Differenz auf kleinem Graubild (Bewegung),
`VNDetectHumanHandPoseRequest` (Hände), `VNRecognizeTextRequest` (Text, auch Handschrift). Alles läuft auf einer
Hintergrund-Warteschlange mit ~3 fps auf 640 px – kaum spürbare Last.

## 1b. Quelle wählbar: Kamera, Bildschirm oder beides

Beim Start (und per Sprache: „schau auf meinen Bildschirm“) wählt man, *wohin* OSKAR schaut:

| Quelle | Wie | Gut für |
|---|---|---|
| **Kamera** | eingebaut, USB, iPhone (Continuity), Desk View | Papier, Küche, Werkbank |
| **Ganzer Bildschirm** | ScreenCaptureKit (`SCStream`, 1–2 fps, OSKARs eigene Fenster ausgeblendet) | allgemeines Mitschauen |
| **Ein Fenster / eine App** | `SCContentFilter` auf ein Fenster; folgt dem Fenster, auch wenn es verdeckt ist | Aufgaben-PDF, Xcode, Excel, Lern-App |
| **Bildschirmbereich** | Rahmen aufziehen | ein Teil eines Fensters, z. B. nur die Aufgabe |
| **Beides** | Kamera + Bildschirm, beide Bilder in einer Prüfung | Löten nach Schaltplan, Kochen nach Rezept am Bildschirm, Klausur rechnen mit Lösungs-PDF |

**Das lokale Auge auf dem Bildschirm** arbeitet anders als bei der Kamera – und noch billiger:
- *Aktivität → Ruhe* kommt aus den Eingaben statt aus Bewegung: Tippen/Klicken hört auf (`CGEventSource`
  „Sekunden seit letzter Eingabe“), z. B. 4 s Tipp-Pause nach einer Formel oder Codezeile.
- *Szenenänderung* = App-/Fensterwechsel (`NSWorkspace`), Seitenwechsel im PDF, neuer Fehler in der Konsole
  (Bilddifferenz im relevanten Bereich).
- *Text statt Bild*, wo möglich: Über die Bedienungshilfen (wie `mac_ui inspect`) liest OSKAR Text direkt aus der App –
  Fehlermeldungen, Zellformeln, Eingabefelder. Das ist genauer als ein Bild und kostet kaum Token; das Bild kommt nur
  dazu, wenn Layout/Grafik wichtig ist.

**Zeigen auf dem Bildschirm:** Statt nur zu sagen „schau dir Zeile 3 an“ kann OSKAR die Stelle mit einem dezenten,
durchsichtigen Overlay markieren (Kreis/Unterstreichung, verschwindet nach ein paar Sekunden). Das ist das digitale
Gegenstück zum Zeigefinger – und für Denkanstöße ideal, weil es auf die Stelle lenkt, ohne die Lösung zu verraten.
OSKAR *beobachtet und berät* nur; selbst eingreifen (klicken, tippen) tut es in diesem Modus nicht, außer man sagt
ausdrücklich „mach du“ – dann übernimmt die vorhandene Mac-Steuerung mit ihren Rückfragen.

**Schutz beim Bildschirm:**
- Nie aufnehmen, solange ein Passwortfeld aktiv ist (`IsSecureEventInputEnabled`).
- Sperrliste von Apps, die nie verschickt werden (Passwort-Manager, Banking, Nachrichten, Mail – einstellbar);
  steht so eine App vorne, pausiert die Bildschirmquelle und der Schwarm zeigt das.
- Mitteilungen/Banner werden ausgeblendet (nur das gewählte Fenster aufnehmen), Bilder werden nie gespeichert.
- macOS fragt einmal nach der Erlaubnis „Bildschirmaufnahme“; das orange Systemsymbol bleibt als ehrlicher Hinweis.

**iPhone/iPad:** Den eigenen Bildschirm kann eine iOS-App nicht einfach mitlesen (nur mit einer Bildschirmübertragungs-
Erweiterung, die man jedes Mal startet). Vorschlag: auf iOS nur Kamera; ein iPad als zweiter Mac-Bildschirm
(Sidecar) oder per Bildschirmspiegelung lässt sich vom Mac aus beobachten.

## 2. Aufgabenprofile

Jedes Profil legt fest: wie das Auge Schlüsselmomente erkennt, wie oft höchstens/mindestens geschaut wird,
welches Modell, wie gesprochen wird und worauf besonders zu achten ist.

| Profil | Schlüsselmoment | Mindest- / Höchstabstand | Modell | Sprechen |
|---|---|---|---|---|
| **Hausaufgaben** | neue Textzeile + 4 s Schreibpause; Blattwechsel; 90 s Stillstand | 8 s / 60 s | Haiku für „hat sich was getan“, **Opus zum Nachprüfen** von Rechnungen/Lösungen | Denkanstöße in Stufen (s. u.), nie die Lösung vorsagen |
| **Backen & Kochen** | Aktivität → 3 s Ruhe; große Szenenänderung | 10 s / 90 s | Haiku | bei Schrittende: kurz loben + nächster Schritt; Timer automatisch |
| **Aufbauen & Reparieren** (Möbel, Lego, Elektronik) | Aktivität → Ruhe; Teile-Wechsel | 10 s / 120 s | Opus (räumliches Verständnis) | nächster Schritt, Warnung bei falschem Teil/falscher Orientierung |
| **Basteln & Malen** | Aktivität → Ruhe | 30 s / 5 min | Haiku | selten, ermutigend, auf Wunsch Tipps |
| **Sport & Haltung** | nur lokal (`VNDetectHumanBodyPoseRequest`) | – | **kein Upload** | Wiederholungen zählen, Haltung korrigieren |
| **Experiment & Zeitraffer** (Teig geht, Pflanze, Farbe trocknet) | fester Takt | 2 min / 15 min | Haiku | nur bei Ergebnis („Teig hat sich verdoppelt“) |
| **Freies Mitschauen** | Szenenänderung + Aktivität → Ruhe | 15 s / 3 min | Haiku | nur auf Frage oder bei Auffälligem |

Profile für den Bildschirm:

| Profil | Schlüsselmoment | Mindest- / Höchstabstand | Modell | Sprechen |
|---|---|---|---|---|
| **Hausaufgaben digital** (PDF, GoodNotes, Online-Übungen) | Tipp-/Stift-Pause 4 s; Seitenwechsel; 90 s Stillstand | 8 s / 60 s | Haiku + Opus zum Nachprüfen | Denkanstoß-Leiter + Markierung auf dem Bildschirm |
| **Programmieren** (Pair-Programming) | Tipp-Pause 6 s; neuer Fehler/Warnung im Build-Log; Test rot | 15 s / 5 min | Opus, Code als Text über Bedienungshilfen | nur bei echten Fehlern/Fallen, kurz; auf Frage ausführlich |
| **Tabellen & Formulare** | Zelle/Feld verlassen; Fehlerwert (`#BEZUG!`, rote Felder) | 10 s / 2 min | Haiku | Formel-/Eingabefehler zeigen, vor dem Absenden Plausibilität prüfen |
| **Sprache & Lern-Apps** | neue Aufgabe in der App | 10 s / 2 min | Haiku | erklärt Fehler nach der App-Rückmeldung, übt mündlich nach |
| **Schreiben** (Text, Bewerbung, Mail) | Absatz fertig (Tipp-Pause 10 s) | 30 s / 5 min | Haiku | nur auf Wunsch oder bei klaren Fehlern; nie während des Tippens |
| **Präsentation üben** | Folienwechsel | pro Folie | Haiku | Rückmeldung zu Folie + Gesagtem (Mikrofon) nach dem Durchlauf |

**Eigenes Profil per Sprache:** „Begleite mich beim Zimtschnecken-Backen“ → ein Planungs-Aufruf (Opus, strukturierte
Ausgabe) wählt das passende Grundprofil, stellt die Schrittliste auf (aus Wissen, aus einem fotografierten Rezept
oder aus einer Webseite), legt Abstände und Warnpunkte fest und fragt höchstens *eine* Rückfrage („Hast du schon
alle Zutaten da?“).

**Adaptive Frequenz:** Jede Antwort des Modells enthält `next_check_s`. Beim Backen kommt nach „Teig 60 Minuten
gehen lassen“ ein langer Abstand (plus Timer), beim Unterheben der Sahne ein kurzer. Das Modell kann auch
„erst wieder schauen, wenn sich was ändert“ wählen.

## 3. Der Blick: was das Modell bekommt und zurückgibt

Eingabe pro Prüfung:
- ein Bild (1024 px lange Seite, JPEG; bei Hausaufgaben auf das Blatt zugeschnitten und schärfer),
- bei Hausaufgaben zusätzlich der **lokal erkannte Text** (hilft bei Handschrift, spart Fehlinterpretationen),
- der **laufende Zustand als Text** statt vieler alter Bilder: Ziel, Schrittliste mit Haken, letzte Beobachtung,
  bereits gegebene Hinweise. Ältere Bilder werden wie heute bei Screenshots durch „[älteres Bild entfernt]“ ersetzt.

Strukturierte Ausgabe (`outputSchema`, gibt es schon in `ClaudeClient.send`):

```json
{
  "observation": "Mehl und Zucker sind in der Schüssel, Butter fehlt noch",
  "step_index": 2, "step_done": false,
  "issue": { "kind": "error|safety|stuck|none", "confidence": 0.0, "where": "Aufgabe 3b, zweite Zeile",
             "box": [0.42, 0.31, 0.20, 0.04] },
  "say": "… oder null, wenn Schweigen besser ist",
  "hint_level": 0,
  "next_check_s": 30,
  "timer": { "minutes": 60, "label": "Teig gehen lassen" }
}
```

`say` bekommt die Emotions-Tags und `[pause …]` wie normale Antworten und läuft durch den vorhandenen
Streaming-Weg von `SpeechOutput`.

## 4. Takt: wann OSKAR spricht – und wann nicht

Der wichtigste Teil für „fühlt sich menschlich an“:

- **Standard ist Schweigen.** Gesprochen wird nur bei `step_done`, `issue` mit genügend Sicherheit (Fehler ≥ 0,75,
  Sicherheit ≥ 0,5) oder auf Frage.
- **Nicht ins Wort fallen:** spricht der Nutzer oder läuft OSKAR schon, wird gewartet (Gesprächsmodus erkennt das).
- **Selbstkorrektur abwarten (Hausaufgaben):** Ein Fehler wird erst angesprochen, wenn das Kind die Zeile verlassen
  hat oder 20 s nichts korrigiert – vielleicht merkt es ihn selbst. Das ist pädagogisch der Kern.
- **Denkanstoß-Leiter** statt Lösung:
  1. Ort: „Schau dir die zweite Zeile von 3b nochmal an.“
  2. Frage: „Was passiert mit dem Vorzeichen, wenn du auf die andere Seite bringst?“
  3. Konzept: kurze Erklärung mit eigenem, *anderem* Beispiel.
  4. Nur auf ausdrücklichen Wunsch: Lösungsweg.
  Jede Stufe erst, wenn die vorige nicht geholfen hat (nächste Prüfung zeigt den Fehler noch).
- **Sicherheit schlägt alles:** Herdplatte an und niemand da, Messer an der Tischkante, Rauch, Kabel im Wasser →
  sofort und deutlich, ohne Abkühlzeit.
- **Abkühlzeit** zwischen normalen Kommentaren (Profil, z. B. 45 s), damit es nicht nervt; Lob sparsam und konkret.
- **Leise Signale statt Worte:** Der Schwarm zeigt „schaut gerade hin“ (kurzes Aufleuchten) – zugleich ehrlicher
  Hinweis, dass ein Bild verschickt wird. Ein leises „mhm“ (vorhandene Rückmeldelaute) bei Schrittende ohne Kommentar.

### Gesprächigkeit (einstellbar, je Profil gemerkt, auch per Sprache)

| Stufe | OSKAR sagt von sich aus |
|---|---|
| Nur auf Frage | nichts – außer Gefahr, Fragen, Hingehaltenem |
| Zurückhaltend | + Fehler, langes Festhängen |
| Begleitend | + kurzer Kommentar mit nächstem Schritt, wenn ein Schritt fertig ist |
| Kommentator | bestätigt jeden Schritt in 2–6 Wörtern, schaut öfter hin |

### Hingehaltenes und Messwerte

- **Etwas in die Kamera halten** (Hand nah an der Kamera, ruhig, Bild verändert): OSKAR schaut sofort hin und geht darauf
  ein – Feedback zur Aufgabe, Infos zur Zutat (was, wie viel im Rezept, worauf achten).
- **Messwert-Wache:** Hat ein Schritt eine Menge/Temperatur und ist eine Anzeige zu sehen, setzt das Modell einen Zielwert;
  das lokale Auge liest die Anzeige ~2× pro Sekunde selbst ab (Texterkennung auf dem Gerät). Bei ~85 % „Gleich da“,
  am Ziel sofort „Stopp, 250 Gramm!“ – ohne Modell, ohne Verzögerung. Lässt sich die Anzeige lokal nicht lesen,
  schaut das Modell alle ~5 s selbst drauf.

## 5. Kamera

- **Auswahl:** eingebaute Kamera, angeschlossene USB-Kamera, **iPhone als Continuity-Kamera** und – besonders
  passend für Hausaufgaben – die **Schreibtischansicht (Desk View)**, die von oben aufs Papier schaut
  (`AVCaptureDevice.DiscoverySession` mit `.builtInWideAngleCamera`, `.external`, `.continuityCamera`,
  `.deskViewCamera`). Gewählt wird pro Profil gespeichert (Hausaufgaben → Desk View, Backen → iPhone auf Ständer).
- **iOS:** Rückkamera, Handy auf einem Ständer in der Küche; großer Bildschirm-Modus mit aktuellem Schritt in
  großer Schrift und Timern; Display bleibt an.
- **Teilen der Kamera:** `PresenceWatch`, `FaceGate` und `MouthWatch` nutzen dieselbe Kamera. Während Mitschauen läuft,
  übernimmt eine gemeinsame Kamera-Quelle (`CameraHub`, analog zu `AudioHub`) und verteilt Bilder an alle Nutzer;
  die Anwesenheit bekommt „Person im Bild“ gratis dazu statt eigene Prüfungen zu starten.

## 6. Datenschutz und Kosten

- Bilder gehen **nur an Schlüsselmomenten** raus, nie als Video. Kein Speichern über die Sitzung hinaus
  (Ausnahme: Rückblick-Puffer, s. u., lokal und nur während der Sitzung).
- **Gesichter verpixeln** vor dem Hochladen: standardmäßig aus, Schalter unter Einstellungen → Privatsphäre (z. B. wenn Kinder im Bild sind).
- Sichtbarer Hinweis (Schwarm + Menüleisten-Symbol), automatischer Stopp, wenn 5 Minuten niemand im Bild ist.
- **Kostenschätzung** in der Oberfläche: ein Bild ≈ 1–1,5 k Eingabe-Token. Eine Stunde Backen mit ~60 Prüfungen
  über Haiku kostet wenige Cent; Hausaufgaben mit Opus-Nachprüfung etwas mehr. Optionales Tagesbudget, danach nur
  noch Prüfungen auf Zuruf.

## 7. Weitere sinnvolle Erweiterungen

1. **Rückblick („Was hab ich vorhin reingetan?“):** lokaler Puffer der Schlüsselbilder der Sitzung (wie Rewind für
   Audio). Fragen wie „Hab ich schon Salz rein?“ oder „Wie sah das vor dem Kneten aus?“ beantwortet OSKAR aus den
   gespeicherten Bildern. Am Sitzungsende gelöscht.
2. **Zeigen statt beschreiben:** Fingerspitze aus der Handerkennung → „Was ist das hier?“ schneidet den Bereich um
   den Finger aus und schickt ihn scharf mit. Funktioniert für Aufgaben auf dem Blatt, Zutaten, Bauteile.
3. **Rezept/Anleitung abfotografieren:** Kochbuchseite, Aufgabenblatt oder Aufbauanleitung vor die Kamera halten →
   wird zur Schrittliste; bei Aufgabenblättern kennt OSKAR damit die Aufgabenstellung.
4. **Lernbericht nach den Hausaufgaben:** welche Aufgaben, wo Fehler, welche Themen wackeln, wie viele Denkanstöße
   nötig waren → kurze Zusammenfassung (für das Kind ermutigend formuliert, auf Wunsch für Eltern) und als
   Übungsvorschlag in den vorhandenen Lektionen.
5. **Fokus-Begleiter:** erkennt Handy in der Hand / lange Abwesenheit vom Blatt → sanfter Hinweis; Pausen nach
   ~25 Minuten vorschlagen.
6. **Zeitgefühl beim Backen:** Timer aus dem Rezept automatisch (vorhandene Wecker-Werkzeuge), Ofen vorheizen
   rechtzeitig vorschlagen („In 10 Minuten brauchst du den Ofen – jetzt vorheizen?“), Zutatenmengen beim Halbieren
   umrechnen.
7. **Vorrat:** „Das war das letzte Ei“ (gesehen oder gesagt) → Einkaufsliste/Erinnerung.
8. **Zuschauen lernen (physisch):** Gegenstück zum vorhandenen „Vorführen“ am Mac – der Nutzer backt einmal sein
   Familienrezept vor, OSKAR schreibt die Schritte mit (aus Bildern + Gesagtem) und kann es beim nächsten Mal anleiten.
9. **Sicherheitswache ohne Copilot-Sitzung:** nur das lokale Auge, z. B. „sag Bescheid, wenn die Milch überkocht“
   oder „wenn der Herd an ist und ich weg bin“ – Upload erst beim Verdachtsfall.

## 8. Bausteine im Code

| Datei (neu) | Aufgabe |
|---|---|
| `OSKAR/Copilot/ScreenSource.swift` | ScreenCaptureKit: Bildschirm/Fenster/Bereich, eigene Fenster ausblenden, Sperrliste, Passwortfeld-Pause, Text über Bedienungshilfen |
| `OSKAR/Copilot/ScreenMarker.swift` | durchsichtiges Overlay-Fenster zum Markieren einer Stelle (Koordinaten aus der Modellantwort) |
| `OSKAR/Copilot/CameraHub.swift` | eine Kamera-Sitzung, Geräteauswahl (inkl. Desk View/Continuity), Bilder an mehrere Abnehmer; FaceFeed/MouthWatch später darauf umstellen |
| `OSKAR/Copilot/SceneEye.swift` | lokales Auge: Bewegung, Szenenabstand, Hände, Text, Gesichter verpixeln, Schlüsselmomente als Ereignisse |
| `OSKAR/Copilot/CopilotProfile.swift` | Profile (Tabelle oben) + Planungs-Aufruf für eigene Profile |
| `OSKAR/Copilot/CopilotSession.swift` | Zustand (Ziel, Schritte, Hinweise, Timer), Prüf-Schleife, Taktregeln, Kostenzähler |
| `OSKAR/Copilot/CopilotBrain.swift` | Prompt + `outputSchema`, Bildaufbereitung, Modellwahl (Haiku/Opus), Verlauf mit Bild-Ausdünnung |
| `OSKAR/UI/CopilotView.swift` | Start (Profil, Kamera, Ziel), Live-Vorschau, Schrittliste, Timer; iOS-Küchenansicht in groß |

Anbindung an Vorhandenes:
- **Werkzeug `copilot`** in `ToolBox` (start/stop/status), damit „Begleite mich beim Backen“ per Sprache startet.
- **Gesprächsmodus** läuft während einer Sitzung automatisch mit; Sätze wie „schau mal“, „ist das richtig?“,
  „fertig“, „und jetzt?“ lösen eine sofortige Prüfung aus und hängen das frische Bild an die Frage.
- **Sprechen** über `SpeechOutput` (Streaming, Emotionen, `[pause …]`), Rückmeldelaute über `Fillers`.
- **Anwesenheit:** Während Mitschauen kein Sperren, solange jemand im Bild ist.

## 9. Umsetzung in Phasen

1. **Grundlage (zuerst):** CameraHub mit Geräteauswahl, lokales Auge mit Schlüsselmomenten, Prüf-Schleife mit
   Claude-Bild + strukturierter Ausgabe, Taktregeln, drei Profile (Hausaufgaben, Backen, Freies Mitschauen),
   Start/Stopp in der Oberfläche und per Sprache, „schau mal“ im Gespräch, Gesichter verpixeln, Kostenzähler.
   **Quelle wählbar:** Kamera oder Bildschirm/Fenster (ScreenCaptureKit, Eingabe-Pausen als Schlüsselmoment,
   Sperrliste, Passwortfeld-Pause).
2. **Begleitung:** Schrittliste mit Haken, adaptive Abstände, Denkanstoß-Leiter mit Selbstkorrektur-Wartezeit,
   lokale Texterkennung für Hausaufgaben, Markieren auf dem Bildschirm, Text über Bedienungshilfen,
   Bildschirm-Profile (Programmieren, Tabellen, Lern-Apps), Kamera + Bildschirm gleichzeitig, automatische Timer, Rezept/Aufgabenblatt abfotografieren, iOS-Küchenansicht.
3. **Extras:** Rückblick-Puffer, Zeigegeste, Lernbericht, weitere Profile (Aufbauen, Sport lokal, Zeitraffer),
   Sicherheitswache, physisches Vorführen-Lernen.

## 10. Offene Entscheidungen (mit Vorschlag)

- **Umgesetzt (Phase 1):** Ohne Claude-Schlüssel nimmt der Blick die KI-Toolbox (schnell: `google.gemini-3.8-flash`,
  stark: `google.claude-opus-5.5`; überschreibbar über die UserDefaults `copilotKitFast`/`copilotKitStrong`).
- **Lokales Modell als Blick?** Apples On-Device-Modell kann (Stand heute) keine Bilder. Vorschlag: lokales Auge +
  Claude für den Blick; ohne Claude-Schlüssel nur Sport/Sicherheitswache (rein lokal).
- **Wer nutzt die Hausaufgaben-Begleitung?** Für Kinder: Lösungen grundsätzlich nie vorsagen, Lernbericht für Eltern
  optional. Für Erwachsene/Studium: Leiter überspringbar („sag's mir einfach“).
- **Haiku vs. Opus:** Vorschlag Haiku für Routineblicke, Opus nur zum Nachprüfen von Lösungen und für Aufbau-Profile.
