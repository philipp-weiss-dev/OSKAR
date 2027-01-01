"""Chatterbox V3 für OSKAR vorbereiten: nur der Sprachteil (T3, Text → Sprach-Bausteine) wird auf 8 Bit verkleinert.
Der Klangteil (Bausteine → Ton) bleibt in voller Genauigkeit, denn er bestimmt, wie sauber die Stimme klingt.

Aufruf: python prepare-v3.py [Zielordner]   (Standard: ~/OSKARVoice/models/chatterbox-v3)
"""
import json, os, shutil, sys
from pathlib import Path

import mlx.core as mx
from huggingface_hub import snapshot_download

REPO, REVISION = "mlx-community/chatterbox-multilingual-v3", "03565773edd72e949572557597af8063bb49a18a"
GROUP, BITS = 64, 8

target = Path(sys.argv[1] if len(sys.argv) > 1 else "~/OSKARVoice/models/chatterbox-v3").expanduser()
src = Path(snapshot_download(REPO, revision=REVISION,
                             allow_patterns=["model.safetensors", "config.json", "tokenizer.json", "Cangjie5_TC.json"]))
# Erst vollständig in einen Nebenordner schreiben – ein abgebrochener Lauf hinterlässt kein halbes Modell
tmp = target.with_name(target.name + ".tmp")
shutil.rmtree(tmp, ignore_errors=True)
tmp.mkdir(parents=True)

out = {}
for key, w in mx.load(str(src / "model.safetensors")).items():
    layer = key.startswith("t3.tfmr.") and key.endswith("_proj.weight") and w.ndim == 2
    if layer:
        q, scales, biases = mx.quantize(w.astype(mx.float16), group_size=GROUP, bits=BITS)
        base = key[: -len("weight")]
        out[key], out[base + "scales"], out[base + "biases"] = q, scales, biases
    elif key.startswith("t3.") and w.dtype == mx.float32:
        out[key] = w.astype(mx.float16)
    else:
        out[key] = w
    mx.eval(*[v for k, v in out.items() if k.startswith(key[: -len("weight")] if layer else key)])
mx.save_safetensors(str(tmp / "model.safetensors"), out, metadata={"format": "mlx"})

config = json.loads((src / "config.json").read_text())
config["quantization"] = {"group_size": GROUP, "bits": BITS}
(tmp / "config.json").write_text(json.dumps(config, indent=2))
for name in ("tokenizer.json", "Cangjie5_TC.json"):
    shutil.copy(src / name, tmp / name)

shutil.rmtree(target, ignore_errors=True)
os.replace(tmp, target)
print(f"Stimm-Modell bereit: {target} ({(target / 'model.safetensors').stat().st_size / 1e9:.1f} GB)")
