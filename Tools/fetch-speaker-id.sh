#!/bin/sh
# Lädt das Modell für „Bekannte Stimmen“ (WeSpeaker ResNet34-LM, 26,5 MB) nach OSKAR/Resources/SpeakerID/.
# Läuft über sherpa-onnx auf dem Gerät – dafür vorher Tools/fetch-thorsten.sh ausführen.
set -e
cd "$(dirname "$0")/.."
DIR=OSKAR/Resources/SpeakerID
SUM=ce2c5db3fb2c438f1d58de35577c951bc27ea0d41ef74968de4a480a1a59e39b
URL=https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_resnet34_LM.onnx
if [ -f "$DIR/SpeakerID.onnx" ]; then echo "Schon da: $DIR/SpeakerID.onnx"; exit 0; fi
mkdir -p "$DIR"
curl -fL -o "$DIR/SpeakerID.tmp" "$URL"
if ! echo "$SUM  $DIR/SpeakerID.tmp" | shasum -a 256 -c - >/dev/null; then
  rm "$DIR/SpeakerID.tmp"
  echo "Prüfsumme stimmt nicht – Download verworfen." >&2
  exit 1
fi
mv "$DIR/SpeakerID.tmp" "$DIR/SpeakerID.onnx"
echo "Fertig: $DIR/SpeakerID.onnx"
