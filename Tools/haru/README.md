# Haru – Gesprächsmodus in Full-Duplex

[Haru-4B](https://github.com/higurashi-ai/Haru) von higurashi ist ein offenes Sprachmodell, das **gleichzeitig zuhört und spricht**
(Frames zu 133 ms, auf Basis von Qwen3.5-4B). Es antwortet mit „mhm“, lässt sich unterbrechen und fällt selbst mal ins Wort –
wie ein echtes Gegenüber. OSKAR nutzt es als alternativen Gesprächsmodus; der klassische Modus (hören → antworten) bleibt.

Haru läuft komplett lokal über MLX. OSKAR startet den Server (`python -m haru_mlx.native`) selbst, sobald ein Gespräch beginnt,
hält ihn danach einige Minuten warm und beendet ihn beim Beenden von OSKAR. Stürzt OSKAR ab oder wird hart beendet,
merkt der Server das (ein kleiner Wächter vor `haru_mlx.native` achtet auf OSKARs stdin-Pipe) und beendet sich selbst;
übrig gebliebene Server früherer Läufe räumt OSKAR beim Start auf.

## Voraussetzungen

- Mac mit Apple-Chip, **mindestens 16 GB Arbeitsspeicher**
- rund **10 GB** Platz für das Modell (Hugging-Face-Cache, `~/.cache/huggingface`)
- Python 3.10 oder neuer (`brew install python@3.12`)
- Kopfhörer empfohlen. Ohne Kopfhörer unterdrückt OSKAR das Echo der Lautsprecher (Voice Processing), ganz perfekt ist das nie.

## Einrichten

```bash
Tools/haru/setup.sh            # nach ~/Haru
Tools/haru/setup.sh ~/KI/Haru  # oder anderer Ordner
```

Das Skript klont das Repo, legt `haru_mlx/.venv` an, installiert `haru_mlx` und fragt, ob das Modell gleich geladen werden soll
(sonst lädt der Server es beim ersten Start – das dauert dann entsprechend).

Danach in OSKAR: **Einstellungen → Gesprächsmodus mit Haru** → Ordner wählen → **Server testen** → Schalter an.
Mit „8-Bit-Modell“ (Standard) braucht Haru weniger Speicher und rechnet schneller; die Anzeige „ms pro Schritt“ muss unter 133 ms liegen,
sonst stockt das Gespräch.

## Bedienung

- Gesprächsmodus starten wie gewohnt („Lass uns reden“ oder der Gesprächsknopf).
- **Aufträge im Gespräch** (Einstellung „Aufträge im Gespräch erledigen“, Standard an): Sag „Oskar, …“ oder einen klaren
  Auftrag wie „Stell einen Timer auf zehn Minuten“. Haru sagt kurz, dass er sich kümmert, der normale Assistent erledigt es
  im Hintergrund, und sobald du eine Pause machst, spricht Haru das Ergebnis mit seiner eigenen Stimme. Das Gespräch läuft
  dabei weiter. Das braucht den OSKAR-Patch (`inject.patch`, spielt `setup.sh` automatisch ein).
- Ohne Patch oder mit ausgeschalteter Einstellung endet das Haru-Gespräch bei „Oskar, …“ und der normale Assistent übernimmt.
- „Danke, das war's“ oder „Tschüss“ beendet das Gespräch, ebenso eine Minute Stille (einstellbar).
- Mitgeschrieben wird lokal mit Apples Spracherkennung; Harus eigene Worte erscheinen ebenfalls im Chat.

## Stimme

Haru spricht mit der Stimme einer kurzen Probe (3 Sekunden bis 3 Minuten, eine Person, ohne Musik).

- **Standard:** OSKARs eigene Stimme. OSKAR rendert einmal ~20 Sekunden Text mit der eingestellten Stimme
  (Thorsten oder Apple-Stimme) nach `~/Library/Caches/OSKAR/Haru/` und gibt sie Haru als Probe.
- **Eigene Probe:** WAV, FLAC oder Ogg (MP3/M4A nur mit `ffmpeg`).

**Nutze nur Stimmen, für die du die Rechte hast** – deine eigene oder eine mit ausdrücklicher Erlaubnis der Person.
Fremde Stimmen ohne Einwilligung zu klonen ist nicht erlaubt. Thorsten steht unter CC0; bei Apple-Systemstimmen bleibt die
Probe lokal auf diesem Mac und wird nur für Haru verwendet.

## Lizenz

Haru (Code und Modell Haru-4B) steht unter der **Apache-2.0-Lizenz** (siehe LICENSE im Haru-Repo). Das Repo und das Modell
werden nicht mit OSKAR ausgeliefert, sondern von `setup.sh` bzw. beim ersten Start geladen.

## Technik

- Unix-Socket `$TMPDIR/oskar-haru.sock` (eigener Pfad, kollidiert nicht mit Haru.app), immer nur ein Client.
- Rahmen: 1 Byte Typ + u32 Länge (little endian) + Nutzlast. Audio in beide Richtungen float32 mono 48 kHz,
  Frame = 6400 Samples. Server schickt Frame k+1, sobald OSKARs Mikrofon-Frame k komplett ist; OSKAR puffert die Wiedergabe
  um Modellschritt + Mikrofonblock + 60 ms vor.
- Persönlichkeit: Charakterkarte (`name` Oskar, `other_name` = dein Name, `persona` aus OSKARs Persönlichkeitsreglern,
  `situation` mit ein paar Notizen aus „Über dich“).
- Typ `0x04` (INJECT, OSKAR-Patch): JSON `{"text": "…"}`. Der Server legt die Tokens als Text vor, den Haru als Nächstes
  sagt. Sie ersetzen die nächsten nicht-stillen Text-Tokens, nach etwa 0,8 s Stille wird Haru sanft zum Sprechen angestoßen.
  Leerer Text verwirft das Vorgelegte. Der Server meldet `"features": ["inject"]` in seinen Assets.
- Server-Ausgabe landet im OSKAR-Log und unter Einstellungen → Haru → „Ausgabe des Servers“.

## Fehlersuche

| Problem | Lösung |
|---|---|
| „Python-Umgebung fehlt“ | `setup.sh` ausführen bzw. richtigen Ordner wählen (der mit `haru_mlx/`). |
| Start dauert ewig | Beim ersten Mal wird das Modell geladen (~10 GB). Fortschritt steht in den Einstellungen. |
| Haru hört sich selbst | Kopfhörer nutzen; Lautsprecher leiser. |
| Stockt / Aussetzer | 8-Bit-Modell an, andere schwere Apps schließen; Schrittzeit muss unter 133 ms liegen. |
| Server direkt testen | `cd ~/Haru/haru_mlx && .venv/bin/python -m haru_mlx.native --language de --quantize 8` |
