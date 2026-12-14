#!/bin/sh
# Lokale geklonte Stimmen für OSKAR: mlx-audio (MIT) in ~/OSKARVoice/.venv, Modell Chatterbox (8 Bit, ~2,7 GB inkl. Tokenizer).
# Auf Macs ohne Python 3.10+: PYTHON=/pfad/zu/python3.12 sh Tools/voice/setup.sh
set -e
PY="${PYTHON:-python3}"
mkdir -p ~/OSKARVoice && cd ~/OSKARVoice
uv venv .venv --python "$PY"
uv pip install --python .venv/bin/python mlx-audio
.venv/bin/python -c "from mlx_audio.tts.utils import load_model; load_model('mlx-community/chatterbox-8bit'); print('Stimm-Modell bereit.')"
