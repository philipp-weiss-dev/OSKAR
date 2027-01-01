# OSKAR menschlicher machen – Plan für natürliche Gespräche

> Stand 01.01.2027: Haru wurde aus OSKAR entfernt. Der Gesprächsmodus läuft über die normale Gesprächsschleife; die Haru-Stellen unten sind nur noch Planungsgeschichte.

Ziel: OSKAR antwortet so schnell wie ein Mensch (erstes Geräusch < 0,5 s, Inhalt < 1,5 s), lässt sich unterbrechen
und unterbricht selbst, wenn es passt – und spricht in einem Fluss statt in Satzstücken.

## 1. Wo die Zeit heute verloren geht

Der klassische Modus ist eine strikte Kette – jedes Glied wartet auf das vorige:

| Schritt | Heute | Verlust |
|---|---|---|
| Ende erkennen | feste Pause von 1,3–1,4 s (`SpeechInput.listen(silence:)`) | **~1,4 s tote Zeit, bei jeder Antwort** |
| Denken | `ClaudeClient.send` ohne Streaming, Opus 5.5, Werkzeug-Schleifen; erst die *ganze* Antwort kommt zurück | **2–8 s** |
| Sprechen | Ausgabe startet erst mit der fertigen Antwort; Abschnitte je Emotion/Satz einzeln gerendert, Apple-Stimme mit Tonhöhenwechseln je Abschnitt | 0,3–0,8 s bis zum ersten Ton, hörbare Brüche in der Satzmelodie |
| Unterbrechen | per Wortanalyse (≥ 4 eigene Wörter oder Widerspruch), Echo wird aus dem Text herausgerechnet | erst nach ~1–2 s, OSKAR verstummt abrupt mitten im Wort |

Haru (Full-Duplex) löst Turn-Taking, Unterbrechen und „mhm“ bereits – hat aber **kein Werkzeugwissen**: Bei „Oskar, …“
endet das Gespräch und der klassische Modus übernimmt. Zwei getrennte Welten.

## 2. Leitidee: Mund und Kopf trennen

Menschen reagieren *sofort* (Blick, „hm“, Luftholen) und denken parallel. OSKAR soll genauso aus zwei Schichten bestehen:

- **Mund** – schnell, lokal, immer da: erkennt das Turn-Ende, antwortet mit Rückmeldelauten, beginnt den Satz, lässt sich
  unterbrechen. Latenz in Millisekunden.
- **Kopf** – langsam, klug: Claude / lokales Modell mit Werkzeugen. Liefert Inhalt *stückweise* an den Mund, statt am Ende
  einen fertigen Block.

Alle Ideen unten sind Bausteine dieser Trennung.

## 3. Bausteine

### A. Messen, bevor wir optimieren (Grundlage)
- Zeitstempel pro Gesprächsrunde: Sprechende erkannt → Endpunkt → erster Token → erster Ton → Antwort fertig.
- Kleine Anzeige in Einstellungen → Gesprächsmodus („Ø Reaktionszeit 2,8 s, Ziel < 0,8 s“) und Log-Zeile pro Runde.
- Ohne diese Zahlen wissen wir nicht, welcher Baustein wirklich hilft.

### B. Semantisches Turn-Ende statt fester Pause *(größter Einzelgewinn)*
- **Smart Turn v3** (Pipecat, offen, Whisper-Tiny + Klassifikator, 23 Sprachen inkl. Deutsch, läuft auf 16-kHz-Audio der
  letzten ≤ 8 s) als Core-ML-Modell einbinden. Es hört an Tonfall und Satzmelodie, ob der Satz fertig ist.
- Kombiniert mit dem Text der Erkennung: abgeschlossene Frage → 250 ms warten; „ähm …“, „und dann“, steigende Stimme → bis 2 s.
- Lernt mit: OSKAR merkt sich die typische Pausenlänge des Nutzers (manche denken länger nach) und passt die Schwelle an.
- **Out-of-the-box: Lippen als Signal.** OSKAR hat schon Kamera-Anwesenheit (FaceGate) und Lippenlesen (SilentSpeechKit).
  Bewegt sich der Mund noch → nicht fertig, auch wenn es still ist. Schaut der Nutzer zum Bildschirm → spricht er mit OSKAR
  (kein Weckwort nötig). Genau so erkennen Menschen, wann sie dran sind.

### C. Spekulativ denken, während der Nutzer noch spricht
- SpeechAnalyzer liefert laufend Zwischentexte. Ab erkennbarer Absicht („Wie wird das Wetter morgen …“) startet der Kopf
  schon – Werkzeuge vorab abfragen (Wetter, Kalender), Antwort vorbereiten.
- Am Turn-Ende: Stimmt der endgültige Text im Kern mit dem spekulierten überein → Antwort ist schon da (gefühlt 0 s).
  Sonst verwerfen und neu. Kostet etwas mehr Tokens, spart Sekunden.

### D. Alles streamen, Modell nach Bedarf wählen
- **Streaming-API** für Claude (SSE) und das lokale Modell: Der erste Teilsatz geht an die Stimme, sobald er da ist –
  Grenze ist der Teilsatz (Komma, Gedankenstrich), nicht der ganze Satz.
- **Modell-Routing:** Plaudern, Rückfragen, kurze Fakten → schnelles Modell (Haiku 5.5 oder Apple Intelligence lokal);
  Werkzeuge, Mac-Steuerung, Komplexes → Opus. Optional: schnelles Modell beginnt die Antwort („Moment, ich schau in deinen
  Kalender …“), Opus liefert den Inhalt.
- Werkzeugaufrufe ansagen statt schweigen: Der Kopf meldet „schaue nach“, der Mund macht daraus eine natürliche Überbrückung.

### E. Sofortige Reaktion – der „Luftholer“
- 150–300 ms nach dem Turn-Ende kommt *etwas*: ein kurzes, passendes Signal – „Hm, gute Frage …“, „Klar.“, „Oh.“,
  ein hörbares Einatmen – aber **nur wenn der Kopf länger als ~0,7 s braucht**, sonst gleich die Antwort.
- Vorgerenderte, kurze Clips in OSKARs Stimme (kein Rendern zur Laufzeit), mit Wechsel, damit es nie mechanisch klingt;
  Auswahl nach Absicht (Frage → nachdenklich, Auftrag → „Mach ich.“, Nachricht → Reaktion auf den Inhalt).
- Der Schwarm reagiert gleichzeitig sichtbar (kurzes „Aufmerken“) – auch das ist eine menschliche Rückmeldung.

### F. Für das Ohr schreiben, nicht für den Bildschirm
- Eigener System-Prompt-Teil für Sprachausgabe: kurze Redezüge, gesprochene Syntax („Also, morgen wird's …“), keine
  Aufzählungen, Zahlen gerundet, Gegenfragen erlaubt, lieber anbieten als vollständig sein („Soll ich noch die Details
  sagen?“).
- Längere Inhalte in Häppchen mit natürlichen Übergaben – dem Nutzer Raum zum Reagieren lassen.

### G. Flüssige Stimme ohne Brüche
- **Prosodie-Einheiten statt Emotions-Abschnitte:** Heute wird je Emotion/Satz neu gerendert, die Apple-Stimme springt je
  Abschnitt in der Tonhöhe. Neu: ganze Gedanken (2–3 Sätze) am Stück rendern, Emotion nur noch über Tempo/Wortwahl,
  Abschnittswechsel nur an echten Pausen.
- **Saubere Übergänge:** Stille am Anfang/Ende jedes gerenderten Stücks abschneiden, Pausen gezielt setzen (Komma ~120 ms,
  Punkt ~250 ms, Absatz ~450 ms), kurze Überblendung, einheitliche Lautheit.
- **Bessere lokale Stimme prüfen** (ohne Bezahl-APIs): Kandidaten mit Deutsch und Streaming auf Apple Silicon – Kokoro
  (deutsche Community-Stimme, Core ML), Marvis TTS (mlx-audio-swift, Deutsch), Gradiums Phonon (Deutsch, MLX; Lizenz klären)
  – und **Harus eigene Stimme** (Codec-Modell mit Stimmklon). Blindvergleich im vorhandenen Ordner `Stimmvergleich/`.

### H. Unterbrechen wie ein Mensch
- **Echounterdrückung (Voice Processing) auch im klassischen Modus** – Haru nutzt sie schon (`HaruAudio`). Damit hört OSKAR
  den Nutzer akustisch, nicht erst über Wörter.
- **Zweistufig wie im echten Gespräch:**
  1. Stimme setzt ein → OSKAR wird sofort leiser (ducking, < 100 ms) – wie jemand, der merkt, dass der andere ansetzt.
  2. Innerhalb von ~300 ms: nur „mhm/ja“ → wieder lauter und weiter; echter Einwurf → das laufende Wort zu Ende sprechen,
     dann verstummen. Nie mitten in der Silbe abbrechen.
- **Ehrliches Gedächtnis:** Im Verlauf steht nur, was OSKAR *wirklich gesagt hat*, bis zur Unterbrechung
  (`spokenText` zum Zeitpunkt des Abbruchs) – sonst glaubt das Modell, der Nutzer habe alles gehört.
- **Wiederaufnehmen:** „Wo war ich … ach ja, das Wetter.“ – wenn der Einwurf nur eine Zwischenfrage war.

### I. OSKAR darf auch dazwischengehen – sparsam
- Rückmeldelaute bei langen Redezügen des Nutzers („mhm“, „ah“) an Pausen mit fallender Stimme – im klassischen Modus mit
  vorgerenderten Clips, bei Haru nativ.
- Echtes Unterbrechen nur, wenn es hilft: Missverständnis früh klären („Moment – meinst du morgen oder Montag?“), Antwort
  steht schon fest und der Nutzer wiederholt sich, oder etwas Dringendes (Wecker, Termin in 5 Min). Abschaltbar.

### J. Spiegeln: Tempo und Stil des Nutzers übernehmen
- Sprechtempo des Nutzers aus den Zeitmarken der Erkennung messen und OSKARs Tempo leicht angleichen.
- Knappe Nutzer → knappe Antworten; erzählfreudige → mehr Plauderei. Morgens ruhiger, abends lockerer.

### K. Haru als Mund, Claude als Kopf *(der große Wurf)*
- Haru führt das Gespräch – zuhören, „mhm“, Turn-Taking, Unterbrechen, alles in einem Modell. Parallel läuft die
  Mitschrift (`HaruTranscriber`) an den Kopf, der Aufträge **erkennt, ohne dass „Oskar, …“ gesagt werden muss**, und sie
  im Hintergrund ausführt.
- **Ergebnis zurück in Harus Mund:** Der Haru-Server nimmt Kontext heute nur beim Start (`system_prompt`). Er speist aber
  jedes Frame die eigenen Text-Tokens zurück, und `session.py` hat schon einen Mechanismus, Text zu erzwingen
  (`_force_text`). Eine kleine lokale Erweiterung – neue Nachricht `INJECT` (Text) – würde Haru das Ergebnis in eigener
  Stimme und im Gesprächsfluss sagen lassen. Apache-2.0, also erlaubt; gehört als Patch in `Tools/haru/`.
- Rückfall, falls das nicht trägt: Haru überbrückt („Moment, ich schau nach“), OSKARs Stimme sagt das Ergebnis – Haru klingt
  dank Stimmprobe ohnehin wie OSKAR, der Übergang fällt kaum auf.
- Ergebnis: **ein** Gesprächsmodus, der plaudert *und* handelt, statt zwei Welten.

## 4. Reihenfolge

| Phase | Inhalt | Wirkung | Aufwand |
|---|---|---|---|
| **0 – Messen** | A | macht alles Weitere vergleichbar | ½ Tag |
| **1 – Schnelle Gewinne** | D (Streaming + Routing), F (Sprech-Prompt), G (Übergänge, Prosodie-Einheiten), H-Gedächtnis | Reaktionszeit grob halbiert, flüssigere Stimme | 2–3 Tage |
| **2 – Menschliches Timing** | B (Smart Turn + adaptive Pause), E (Luftholer), H (VPIO + zweistufiges Unterbrechen), I (Rückmeldelaute) | gefühlt sofortige Reaktion, natürliches Unterbrechen | 4–6 Tage |
| **3 – Vorausdenken** | C (spekulativ), J (Spiegeln), B-Lippen/Blick | Antworten oft schon fertig, wenn der Nutzer endet | 3–5 Tage |
| **4 – Ein Modus** | K (Haru + Kopf, `INJECT`-Spike zuerst) | Full-Duplex mit Werkzeugen | Spike 1–2 Tage, dann 1 Woche |
| **parallel** | G-Stimmvergleich | Entscheidung über die Stimme | 1 Tag |

## 5. Offene Entscheidungen

1. **Richtung:** klassischen Modus menschlich machen (Phasen 1–3) oder direkt auf Haru als Hauptmodus setzen (Phase 4 vorziehen)?
2. **Cloud vs. lokal:** Darf das schnelle Modell Haiku (Cloud) sein, oder soll der Mund strikt lokal bleiben (Apple Intelligence)?
3. **Stimme:** bei Thorsten/Apple bleiben oder eine neue lokale Stimme zulassen, wenn sie im Blindtest gewinnt?
4. **Kamera als Turn-Signal:** gewünscht, oder soll die Kamera fürs Gespräch tabu bleiben?

## Quellen
- Smart Turn (Pipecat): https://github.com/pipecat-ai/smart-turn
- voxturn (offenes Turn-Taking inkl. Unterbrechungen/Rückmeldungen): https://huggingface.co/AustinXiao/voxturn-v1
- mlx-audio-swift (Marvis TTS, Deutsch): https://github.com/Blaizzy/mlx-audio
- Kokoro 82M, deutsche Stimme: https://huggingface.co/prinzsimo/Kokoro-82M-German-Martin
- Phonon via Ollama (Deutsch, Apple Silicon): https://notebookcheck.net/Ollama-for-Mac-Local-text-to-speech-now-available-in-German-too.1435014.0.html
- Haru-4B: https://github.com/higurashi-ai/Haru
