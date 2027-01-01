#!/bin/zsh
# dreh.sh <drehbuch ohne Endung> [max. Sekunden]  – startet die Drehkopie, nimmt ihr Fenster auf, legt roh/<name>.mov und .log ab
set -u
D=${DREH:-$HOME/OSKARDreh}; HIER=${0:a:h}; N=$1; MAX=${2:-60}
export DREH_KIT_URL=$(defaults read de.oskar.assistant kitBaseURL 2>/dev/null) DREH_KIT_MODELL=${DREH_KIT_MODELL:-$(defaults read de.oskar.assistant kitModel 2>/dev/null)}
export DREH_BUCH=$HIER/$N.txt CFFIXED_USER_HOME=$D/heim
ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes' && { echo "Bildschirm ist gesperrt – bitte entsperren"; exit 2 }
caffeinate -d -i -t $((MAX+20)) &   # Bildschirm wach halten, sonst bleibt die Aufnahme leer
WACH=$!; trap "kill $WACH 2>/dev/null" EXIT
mkdir -p $D/roh; rm -f $D/roh/$N.log
$D/dd/Build/Products/Release/OSKAR.app/Contents/MacOS/OSKAR -ApplePersistenceIgnoreState YES > $D/roh/$N.log 2>&1 & APP=$!
for i in {1..100}; do W=$(sed -n 's/.*fensternummer \([0-9]*\).*/\1/p' $D/roh/$N.log | head -1); [[ -n $W ]] && break; sleep .1; done
[[ -z $W ]] && { echo "kein Fenster"; kill $APP; exit 1 }
CFFIXED_USER_HOME= $D/kamera $W $D/roh/$N.mov $MAX > $D/roh/$N.cam 2>&1 & CAM=$!
for i in {1..$((MAX*2))}; do kill -0 $APP 2>/dev/null || break; sleep .5; done
kill -INT $CAM 2>/dev/null; wait $CAM; kill $APP 2>/dev/null
cat $D/roh/$N.cam; grep REGIE $D/roh/$N.log | grep -v taste
