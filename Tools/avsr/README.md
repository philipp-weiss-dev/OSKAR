# Englisches Lippenlesen auf dem Gerät (Auto-AVSR → Core ML)

Erzeugt die Modelle für „Freies Lippenlesen → Englisch – auf dem Gerät“. Sie werden nicht eingecheckt
(Gewichte nur für Forschung/private Nutzung, da auf LRS3 trainiert).

## Einmalig einrichten

```bash
git clone https://github.com/mpc001/auto_avsr Vendor/AutoAVSR
# Gewichte des visuellen LRS3-Modells (siehe Auto-AVSR-README) nach Vendor/AutoAVSR/weights/pytorch_model.pt legen
python3 -m venv .venv-avsr && .venv-avsr/bin/pip install torch coremltools sentencepiece numpy opencv-python-headless
.venv-avsr/bin/python Tools/avsr/convert.py                                   # iPhone: FP16
.venv-avsr/bin/python Tools/avsr/convert.py --precision fp32 --out OSKAR/Resources/LipReadingMac   # Mac: FP32
```

Ergebnis: `AVSREncoder.mlpackage` (variable Länge) und `AVSRDecoder.mlpackage` (Strahlbreite 40, max. 48 Tokens,
Encoder-Speicher einmal für alle Strahlen) plus `avsr_vocab.txt` in `OSKAR/Resources/LipReading/`.
Das Xcode-Projekt bündelt `LipReading/` (FP16, ~0,5 GB) nur fürs iPhone und `LipReadingMac/` (FP32, ~1 GB,
rechnet exakt wie das PyTorch-Original) nur für den Mac. `--quantize` staucht auf 8 Bit (kleiner, ungenauer).

## Genauigkeit messen

In OSKAR: Einstellungen → Lautlos sprechen → Freies Lippenlesen „Englisch“ → **Genauigkeit messen**.
20 Testsätze lautlos sprechen; OSKAR liest jede Aufnahme mit allen Mund-Ausrichtungen, zeigt die Wortfehlerrate
und übernimmt die beste. Die Mundbilder liegen danach unter `~/Library/…/Application Support/OSKAR/LipEval/<Zeit>/`
und lassen sich mit anderen Modellen erneut auswerten:

```bash
Vendor/MultiVSR/.venv/bin/python Tools/avsr/evaluate.py <LipEval-Ordner> --models OSKAR/Resources/LipReadingMac OSKAR/Resources/LipReading --torch
Vendor/MultiVSR/.venv/bin/python Tools/avsr/evaluate.py --selftest --models OSKAR/Resources/LipReading   # Abweichung zu PyTorch
```

`evaluate.py` sucht genau wie `EnglishLipReader` in Swift (Attention 0,9 + CTC-Präfix 0,1, Strahlbreite 40).

Messwerte (Mac M4, warm): Encoder ~0,25 s, Decoder ~0,1 s pro Token-Schritt.

## Auf die eigenen Lippen anpassen (Mac)

In OSKAR: Einstellungen → Lautlos sprechen → **Auf meine Lippen anpassen**. Trainingssätze lautlos aufnehmen
(`Application Support/OSKAR/LipTrain/`), dann „Modell anpassen“. OSKAR startet dafür
`Vendor/MultiVSR/.venv/bin/python Tools/avsr/personalize.py` (Projektordner wird einmal abgefragt):

1. `finetune.py` trainiert vom Originalmodell aus auf allen Trainingsaufnahmen (Encoder, Decoder eingefroren,
   Augmentierung wie Auto-AVSR, Mac-GPU). Jede Runde beginnt wieder beim Original – nichts schaukelt sich auf.
2. Geprüft wird an den Messungen (`LipEval/`); deren Sätze werden nie trainiert.
3. `convert.py --weights … --precision fp32` exportiert nach `PersonalLipModel/new/`. OSKAR kompiliert und
   übernimmt das Modell nach `PersonalLipModel/active/` nur, wenn es weniger Wortfehler macht als das Original.

Das persönliche Modell liest nur freies Englisch; angelernte Sätze vergleicht weiter das Original (dazu passen
deren gespeicherte Beispiele). Pilot mit 20 Aufnahmen: unbekannte Sätze 60 % → 44 % Wortfehler.
