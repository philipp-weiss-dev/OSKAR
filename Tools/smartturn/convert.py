"""Smart Turn v3 (ONNX) → Core ML für OSKAR, mit Prüfung gegen das Original und Referenz für den Selbsttest.

    python convert.py REF.wav OUTDIR
"""
import json
import sys
import urllib.request
import wave
from pathlib import Path

import numpy as np

REPO = "pipecat-ai/smart-turn-v3"
INFERENCE = "https://raw.githubusercontent.com/pipecat-ai/smart-turn/main/inference.py"
SECONDS, RATE = 8, 16000


def load_wav(path):
    with wave.open(str(path)) as w:
        raw = w.readframes(w.getnframes())
        width = w.getsampwidth()
    if width == 4:
        return np.frombuffer(raw, dtype="<f4").astype(np.float32)
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768


def last_8s(audio):
    n = SECONDS * RATE
    audio = audio[-n:]
    return np.pad(audio, (n - len(audio), 0))


def main():
    ref_wav, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    from huggingface_hub import hf_hub_download, list_repo_files

    files = [f for f in list_repo_files(REPO) if f.endswith(".onnx")]
    if not files:
        sys.exit("Kein ONNX-Modell im Repo gefunden.")
    # Volle Genauigkeit bevorzugen (GPU-Variante), sonst die erste
    files.sort(key=lambda f: (("gpu" not in f and "fp32" not in f), "int8" in f or "quant" in f, f))
    onnx_path = hf_hub_download(REPO, files[0])
    print("Modell:", files[0])

    # Vorverarbeitung wie im Original-Code (normalisiert oder nicht)
    try:
        src = urllib.request.urlopen(INFERENCE, timeout=20).read().decode()
        normalize = "do_normalize=True" in src
    except Exception:
        normalize = True
    print("do_normalize:", normalize)

    from transformers import WhisperFeatureExtractor
    fe = WhisperFeatureExtractor(chunk_length=SECONDS)
    audio = last_8s(load_wav(ref_wav))
    feats = fe(audio, sampling_rate=RATE, return_tensors="np", padding="max_length",
               max_length=SECONDS * RATE, truncation=True, do_normalize=normalize).input_features.astype(np.float32)

    import onnxruntime as ort
    sess = ort.InferenceSession(onnx_path, providers=["CPUExecutionProvider"])
    in_name = sess.get_inputs()[0].name
    ref_out = float(np.ravel(sess.run(None, {in_name: feats})[0])[0])
    prob = ref_out if 0 <= ref_out <= 1 else float(1 / (1 + np.exp(-ref_out)))
    print(f"Original (onnxruntime): {prob:.4f}")

    import onnx
    import torch
    from onnx2torch import convert
    graph = onnx.load(onnx_path)
    # onnx2torch kennt Reshape mit allowzero=1 nicht; das wirkt nur bei einer 0 in der Zielform.
    # Abschalten ist hier unkritisch – der Vergleich mit dem Original unten würde jede Abweichung zeigen.
    for node in graph.graph.node:
        if node.op_type == "Reshape":
            for attr in node.attribute:
                if attr.name == "allowzero":
                    attr.i = 0
    model = convert(graph).eval()
    with torch.no_grad():
        traced = torch.jit.trace(model, torch.from_numpy(feats))
        torch_out = float(np.ravel(traced(torch.from_numpy(feats)).numpy())[0])

    import coremltools as ct
    ml = ct.convert(traced, inputs=[ct.TensorType(name="input_features", shape=feats.shape)],
                    convert_to="mlprogram", compute_precision=ct.precision.FLOAT32,
                    minimum_deployment_target=ct.target.macOS14)
    ml_out = float(np.ravel(list(ml.predict({"input_features": feats}).values())[0])[0])
    to_p = lambda x: x if 0 <= x <= 1 else float(1 / (1 + np.exp(-x)))
    print(f"PyTorch: {to_p(torch_out):.4f}  Core ML: {to_p(ml_out):.4f}")
    if abs(to_p(ml_out) - prob) > 0.02:
        sys.exit("Core ML weicht vom Original ab – abgebrochen.")

    target = out / "SmartTurn.mlpackage"
    if target.exists():
        import shutil
        shutil.rmtree(target)
    compiled = out / "SmartTurn.mlmodelc"
    if compiled.exists():
        import shutil
        shutil.rmtree(compiled)
    ml.save(str(target))
    audio.astype("<f4").tofile(out / "reference.f32")
    (out / "reference.json").write_text(json.dumps({"probability": prob, "normalize": normalize, "model": files[0]}))
    print("Gespeichert:", target)


if __name__ == "__main__":
    main()
