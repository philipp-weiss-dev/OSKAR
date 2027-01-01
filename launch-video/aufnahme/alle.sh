#!/bin/zsh
# alle.sh [szene …] – dreht alle Szenen nacheinander neu. Solange den Mac nicht bedienen: Die App muss vorne sein (sonst nur 30 Bilder/s).
H=${0:a:h}; cd $H; S=($@); (( $#S )) || S=(wecker tafel packliste song tanz werk klimax)
export DREH_SCHRIFT=24
for s in $S; do
  unset DREH_WECKER_LEEREN DREH_MERKEN
  [[ $s == wecker ]] && export DREH_WECKER_LEEREN=1
  [[ $s == song ]] && export DREH_MERKEN="$(cat merksatz.txt)"
  M=75; [[ $s == werk ]] && M=270
  D=${DREH:-$HOME/OSKARDreh}
  [[ $s == song || $s == tanz ]] && { $D/ohr $D/roh/$s.f32 46 > $D/roh/$s.ohr 2>&1 & }
  # Tanz: denselben Song kurz vor dem Höhepunkt starten, damit der Schwarm den Takt schon kennt
  if [[ $s == tanz ]]; then
    osascript -e 'tell application "Spotify"' -e 'play track "spotify:track:5TD9DWILo3k2FG7GmxyXML"' -e 'delay 1.5' -e 'set player position to 122' -e 'delay 0.5' -e 'pause' -e 'end tell'
    (sleep 4; osascript -e 'tell application "Spotify" to play') &
  fi
  echo "== $s"; ./dreh.sh $s $M | grep -E "status|Bilder |KAMERA [0-9]"
  [[ $s == song || $s == tanz ]] && osascript -e 'tell application "Spotify" to pause'
done
