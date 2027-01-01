# Launch-Video

60 Sekunden, 1920 × 1080, 60 Bilder/s. Alle Bilder stammen aus der laufenden App, geschnitten in Remotion.

Voraussetzungen: macOS mit Xcode, Node, `uv` und ein `ffmpeg` (Pfad über `FFMPEG=…`, sonst `~/OSKARFilm/ff`). Einmalig `npm install`.

## Neu rendern
```bash
npm run ton        # mischt public/ton.wav
npm run vorschau   # halbe Größe -> out/vorschau.mp4
npm run film       # fertig -> out/oskar-launch.mp4
npm run thumbnail  # -> out/thumbnail.png
```
Einzelne Standbilder zum Prüfen: `pruefen/bilder.sh 12.5 36 48` legt sie in `out/bilder` ab.

Der Bildschirm muss dabei an und der Mac entsperrt sein, sonst zeichnet der Browser nichts.

## Texte ändern
Alle Texte stehen in `src/texte.json`, Farben und Größen in `src/tokens.ts`. Schnitte (`T`) und Kamerafahrten (`B`) stehen oben in `src/Film.tsx`.

## Song tauschen
1. Neue Datei als `assets/song.wav` ablegen (48 kHz, Stereo).
2. In `src/schnitt.json` Songstart und Kürzung anpassen (`songRaus` und `songRein` sind Sekunden im Song).
3. In `src/Film.tsx` die Zeiten `T` auf die Taktschläge des neuen Songs legen.
4. `aufnahme/merksatz.txt` anpassen und die Szene `song` neu drehen, damit Oskar im Bild denselben Titel startet.

## Aufnahmen neu drehen
Gedreht wird mit einer Kopie der App und einem eigenen, leeren Profil. Echte Chats, Wecker und Einstellungen kommen nicht ins Bild. Die KIT-Zugangsdaten und die Spotify-Anmeldung der echten App werden mitbenutzt.

```bash
mkdir -p ~/OSKARDreh/app
rsync -a --exclude launch-video --exclude .git ../ ~/OSKARDreh/app/
aufnahme/bauen.sh                     # Kopie anpassen und bauen
aufnahme/alle.sh                      # alle Szenen, oder z. B. alle.sh tafel
python3 aufnahme/entwickeln.py        # schneiden -> public/szenen
```
- Während des Drehs den Mac nicht bedienen: Die App muss vorne sein, sonst läuft sie nur mit 30 Bildern/s.
- `song` und `tanz` starten wirklich Musik in Spotify und pausieren sie danach. `ohr` nimmt dabei den Mac-Ton auf (`roh/*.f32`, nur zum Messen): Damit lässt sich bestimmen, welche Songstelle in welchem Bild läuft. Im Film gehört zu Sekunde t ab der Kürzung die Songstelle `songRein + t − songStart − songRaus`; danach richtet sich `ab` von `tanz` in `auswahl.json`.
- Die Drehbücher sind die `.txt`-Dateien in `aufnahme/`. Welcher Ausschnitt in den Film kommt, steht in `aufnahme/auswahl.json`.
- Oskar antwortet jedes Mal etwas anders. Nach einem neuen Dreh Ausschnitte prüfen. `klimax` öffnet die in `werk` gebaute App beim Namen (hier „Reisekasse“) und lässt Oskar Beispielausgaben eintragen: Namen anpassen und die Beträge nachrechnen.
- `entwickeln.py` (braucht numpy) gibt jedem Bild genau einen Platz im 60er-Raster und entfernt einzelne flackernde Bilder. Die Kamera muss mit `minimumFrameInterval = .zero` aufnehmen, sonst fehlen Bilder und der Film zittert.
- Nach einem neuen Dreh von `song` müssen die Tastenzeiten in `src/tasten.json` zum Protokoll passen (erste Taste bei 0,6 s).

## Musik
- Titel: „The End Of The World“ (aus „Avengers: Doomsday“)
- Interpretin: SIENNA SPIRO
- Quelle: eigene Datei, abgelegt als `assets/song.wav` (nicht im Repository)
- Rechte: urheberrechtlich geschützt, keine freie Lizenz. Das Video ist nur für private Nutzung.
- Bearbeitung: für das Video gekürzt
