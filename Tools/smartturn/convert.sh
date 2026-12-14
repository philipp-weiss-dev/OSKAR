#!/bin/bash
# Holt Smart Turn v3 (Pipecat, BSD-2-Clause) und wandelt es für OSKAR in ein Core-ML-Modell um.
#
#   Tools/smartturn/convert.sh            (PYTHON=… für ein anderes Python ≥ 3.10)
#
# Ergebnis: ~/Library/Application Support/OSKAR/SmartTurn/ (Modell + Referenz für OSKARs Selbsttest).
# Optional – ohne Modell erkennt OSKAR das Satzende nur am Text.
set -euo pipefail
cd "$(dirname "$0")"
PY="${PYTHON:-python3}"
if ! "$PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
  UV_PY=$(ls -d "$HOME"/.local/share/uv/python/cpython-3.1[0-9]*/bin/python3.1[0-9] 2>/dev/null | head -1 || true)
  if [ -n "$UV_PY" ]; then PY="$UV_PY"; else
    echo "Python 3.10 oder neuer nötig (z. B. PYTHON=python3.12 $0)." >&2; exit 1
  fi
fi
[ -x .venv/bin/python ] || "$PY" -m venv .venv
.venv/bin/python -m pip install --quiet --upgrade pip
.venv/bin/python -m pip install --quiet numpy onnx onnxruntime onnx2torch torch coremltools transformers huggingface_hub
OUT="$HOME/Library/Application Support/OSKAR/SmartTurn"
mkdir -p "$OUT"
# Referenzaufnahme: ein fertiger deutscher Satz (Stimme Anna, 16 kHz mono)
TMP=$(mktemp -d)
say -v Anna -o "$TMP/ref.aiff" "Kannst du mir sagen, wie das Wetter morgen in Berlin wird?"
afconvert -f WAVE -d LEI16@16000 -c 1 "$TMP/ref.aiff" "$TMP/ref.wav"
.venv/bin/python -I convert.py "$TMP/ref.wav" "$OUT"
rm -rf "$TMP"
echo "Fertig: $OUT – OSKAR lädt das Modell beim nächsten Start."
