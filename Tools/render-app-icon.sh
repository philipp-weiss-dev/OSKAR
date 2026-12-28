#!/bin/bash
# Rendert alle App-Icons (OSKARs Blau und die Persona-Farben für iOS) in den Asset-Katalog.
# Aufruf: Tools/render-app-icon.sh [Asset-Katalog]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O -parse-as-library "$root/Tools/render-app-icon.swift" "$root/OSKAR/App/AppIconArt.swift" -o "$tmp/render"
"$tmp/render" "${1:-$root/OSKAR/Assets.xcassets}"
