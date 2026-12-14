#!/bin/bash
# Richtet Haru (Full-Duplex-Sprachmodell von higurashi, Apache-2.0) für OSKARs Gesprächsmodus ein.
#
#   Tools/haru/setup.sh [Zielordner]     (Standard: ~/Haru)
#
# Klont das Repo, legt haru_mlx/.venv an, installiert haru_mlx und lädt auf Wunsch das Modell (~10 GB) vorab.
# Danach in OSKAR: Einstellungen → Gesprächsmodus mit Haru → Ordner wählen → „Server testen“.
set -euo pipefail

TARGET="${1:-$HOME/Haru}"
REPO_URL="https://github.com/higurashi-ai/Haru.git"
HF_REPO="higurashi-ai/Haru-4B"

echo "Haru für OSKAR einrichten → $TARGET"

# Apple-Chip?
if [ "$(uname -m)" != "arm64" ]; then
  echo "Haru läuft über MLX und braucht einen Mac mit Apple-Chip (M1 oder neuer)." >&2
  exit 1
fi

# Arbeitsspeicher (16 GB sind das praktische Minimum)
MEM_GB=$(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))
if [ "$MEM_GB" -lt 16 ]; then
  echo "Achtung: Dieser Mac hat ${MEM_GB} GB Arbeitsspeicher – für Haru sind 16 GB das Minimum."
  read -r -p "Trotzdem fortfahren? [j/N] " ok
  case "$ok" in j|J|y|Y) ;; *) exit 1 ;; esac
fi

# Python ≥ 3.10
PY="${PYTHON:-python3}"
if ! command -v "$PY" >/dev/null 2>&1; then
  echo "python3 fehlt. Installieren z. B. mit: brew install python@3.12" >&2
  exit 1
fi
if ! "$PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)'; then
  echo "Haru braucht Python 3.10 oder neuer ($("$PY" --version) gefunden). Z. B.: brew install python@3.12, dann PYTHON=python3.12 $0" >&2
  exit 1
fi

PATCH="$(cd "$(dirname "$0")" && pwd)/inject.patch"

# Repo holen oder aktualisieren (OSKARs Patch vorher zurücknehmen, damit pull sauber geht)
if [ -d "$TARGET/.git" ]; then
  echo "Repo existiert schon – aktualisiere …"
  if git -C "$TARGET" apply -R --check "$PATCH" 2>/dev/null; then git -C "$TARGET" apply -R "$PATCH"; fi
  git -C "$TARGET" pull --ff-only
else
  git clone --depth 1 "$REPO_URL" "$TARGET"
fi

# OSKAR-Erweiterung: Text einspeisen (INJECT) – Haru sagt Ergebnisse von OSKARs Werkzeugen in eigener Stimme
if git -C "$TARGET" apply --check "$PATCH" 2>/dev/null; then
  git -C "$TARGET" apply "$PATCH" && echo "OSKAR-Patch (INJECT) angewendet."
elif git -C "$TARGET" apply -R --check "$PATCH" 2>/dev/null; then
  echo "OSKAR-Patch (INJECT) ist schon drin."
else
  echo "Hinweis: OSKAR-Patch passt nicht zu dieser Haru-Version – Aufträge laufen dann über OSKARs eigene Stimme." >&2
fi

# Python-Umgebung in haru_mlx/.venv (dort sucht OSKAR)
cd "$TARGET/haru_mlx"
if [ ! -x .venv/bin/python ]; then
  "$PY" -m venv .venv
fi
.venv/bin/python -m pip install --upgrade pip
.venv/bin/python -m pip install -e .

# ffmpeg nur nötig für Stimmproben als MP3/M4A (WAV/FLAC/Ogg gehen ohne)
if ! command -v ffmpeg >/dev/null 2>&1 && [ ! -x /opt/homebrew/bin/ffmpeg ]; then
  echo "Hinweis: ffmpeg fehlt – Stimmproben dann als WAV/FLAC/Ogg nehmen (oder: brew install ffmpeg)."
fi

# Modell vorab laden (sonst beim ersten Start in OSKAR)
echo
echo "Das Modell $HF_REPO ist rund 10 GB groß. Es kann jetzt geladen werden – oder später beim ersten Gespräch."
FREE_GB=$(( $(df -k "$HOME" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
echo "Freier Platz im Benutzerordner: ${FREE_GB} GB."
read -r -p "Modell jetzt laden? [j/N] " dl
case "$dl" in
  j|J|y|Y)
    if [ -x .venv/bin/hf ]; then
      .venv/bin/hf download "$HF_REPO"
    elif [ -x .venv/bin/huggingface-cli ]; then
      .venv/bin/huggingface-cli download "$HF_REPO"
    else
      .venv/bin/python -c "from huggingface_hub import snapshot_download; print(snapshot_download('$HF_REPO'))"
    fi
    ;;
  *) echo "Übersprungen – OSKAR lädt das Modell beim ersten Start." ;;
esac

echo
echo "Fertig. In OSKAR: Einstellungen → Gesprächsmodus mit Haru → Ordner „$TARGET“ wählen → „Server testen“."
echo "Zum Ausprobieren ohne OSKAR: cd \"$TARGET/haru_mlx\" && .venv/bin/python -m haru_mlx.native --language de --quantize 8"
