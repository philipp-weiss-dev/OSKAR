#!/bin/sh
# Lokale geklonte Stimmen für OSKAR: mlx-audio (MIT) in ~/OSKARVoice/.venv, Modell Chatterbox V3
# (Download ~3,2 GB inkl. Tokenizer, danach auf 1,2 GB verkleinert).
# Auf Macs ohne Python 3.10+: PYTHON=/pfad/zu/python3.12 sh Tools/voice/setup.sh
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="${PYTHON:-python3}"
mkdir -p ~/OSKARVoice && cd ~/OSKARVoice
uv venv .venv --python "$PY"
uv pip install --python .venv/bin/python mlx-audio
.venv/bin/python "$HERE/prepare-v3.py"
.venv/bin/python -c "import os; from mlx_audio.tts.utils import load_model; load_model(os.path.expanduser('~/OSKARVoice/models/chatterbox-v3')); print('Stimm-Modell geladen.')"
