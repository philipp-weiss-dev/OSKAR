#!/bin/zsh
# Baut OSKARs iPhone-Hand und legt sie dort ab, wo OSKAR auf dem Mac sie findet. Löscht nichts, überschreibt nur den alten Stand.
# Alle 7 Tage nötig (kostenloses Apple-Entwicklerkonto). Aufruf: Tools/iphone-hand/install.sh <UDID des iPhones>
set -euo pipefail
udid=${1:?"UDID fehlt (Xcode > Window > Devices and Simulators)"}
here=${0:A:h}
build="$HOME/Library/Caches/OSKAR-iphone-hand"
target="$HOME/Library/Application Support/OSKAR/iphone-hand"
xcodebuild build-for-testing -quiet -allowProvisioningUpdates -project "$here/OSKARHand.xcodeproj" -scheme OSKARHand \
  -destination "id=$udid" -derivedDataPath "$build"
mkdir -p "$target"
chmod 700 "$target"
ditto "$build/Build/Products" "$target"
echo "Fertig: $target"
