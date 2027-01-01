#!/bin/zsh
# Baut Drehkopie und Kamera. Die Kopie muss schon in $DREH/app liegen (siehe README).
D=${DREH:-$HOME/OSKARDreh}; H=${0:a:h}
python3 $H/drehkopie.py $D/app || exit 1
swiftc -O $H/kamera.swift -o $D/kamera 2>/dev/null &
swiftc -O $H/ohr.swift -o $D/ohr 2>/dev/null &
cd $D/app && xcodebuild -project OSKAR.xcodeproj -scheme OSKAR -configuration Release -destination 'platform=macOS' -derivedDataPath $D/dd -skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile -skipMacroValidation ONLY_ACTIVE_ARCH=YES build > $D/bau.log 2>&1
wait; grep -hE "error: |^\*\* BUILD" $D/bau.log | sort -u | cut -c1-250 | head
