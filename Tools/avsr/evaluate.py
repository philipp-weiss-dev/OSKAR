"""Misst die Genauigkeit des englischen Lippenlesens (Wortfehlerrate, WER) für verschiedene Ausrichtungen und Modelle.

Eingabe: ein Ordner aus OSKARs Messmodus (Einstellungen → Lautlos sprechen → Genauigkeit messen) mit
  results.json  – Liste {index, reference, ...}
  NN-<ausrichtung>.gray – Mundbilder 88×88 Graustufen, 25 Bilder/s (bereits umgerechnet)

Aufruf (aus dem Projektordner):
  Vendor/MultiVSR/.venv/bin/python Tools/avsr/evaluate.py <ordner> [--models DIR ...] [--torch] [--beam 40]
  Vendor/MultiVSR/.venv/bin/python Tools/avsr/evaluate.py --selftest --models DIR ...   # Abweichung zu PyTorch ohne Aufnahmen

--torch dekodiert zusätzlich mit dem PyTorch-Original in voller Genauigkeit (FP32) – die Messlatte.
"""
import argparse, glob, json, os, sys, time
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.abspath(os.path.join(HERE, "..", ".."))
L, D = 48, 768
MEAN, STD = 0.421, 0.165


# ---------- Backends: encode(frames) → (mem [n,D], ctc [n,V]); decode(tokens [B,L], mem, n) → logp [B,L,V]

class CoreMLBackend:
    def __init__(self, folder):
        import coremltools as ct
        self.name = "CoreML " + os.path.basename(os.path.normpath(folder))
        cu = ct.ComputeUnit.CPU_AND_GPU
        self.enc = ct.models.MLModel(os.path.join(folder, "AVSREncoder.mlpackage"), compute_units=cu)
        self.dec = ct.models.MLModel(os.path.join(folder, "AVSRDecoder.mlpackage"), compute_units=cu)
        spec = self.dec.get_spec()
        shapes = {i.name: list(i.type.multiArrayType.shape) for i in spec.description.input}
        self.B = shapes["tokens"][0]
        self.memB, self.T = shapes["memory"][0], shapes["memory"][1]

    def encode(self, x):
        o = self.enc.predict({"frames": x[None, :, None].astype(np.float32)})
        return o["encoded"][0].astype(np.float64), o["ctc"][0].astype(np.float64)

    def decode(self, toks, mem):
        n = len(mem)
        m = np.zeros((self.memB, self.T, D), np.float32); m[:, :n] = mem
        k = np.zeros((self.memB, self.T), np.float32); k[:, :n] = 1
        return self.dec.predict({"tokens": toks.astype(np.int32), "memory": m, "mask": k})["logp"].astype(np.float64)


class TorchBackend:
    def __init__(self, beam):
        import torch
        argv = sys.argv; sys.argv = [os.path.join(HERE, "convert.py"), "--beam", str(beam)]
        sys.path.insert(0, HERE)
        cwd = os.getcwd()
        import convert  # lädt das Modell (gleiche Patches wie für Core ML, rechnerisch gleichwertig)
        os.chdir(cwd); sys.argv = argv
        self.torch = torch
        self.enc, self.dec = convert.Encoder(convert.model).eval(), convert.Decoder(convert.model).eval()
        self.name, self.B = "PyTorch FP32", beam

    def encode(self, x):
        with self.torch.no_grad():
            e, c = self.enc(self.torch.from_numpy(x[None, :, None].astype(np.float32)))
        return e[0].double().numpy(), c[0].double().numpy()

    def decode(self, toks, mem):
        t = self.torch
        with t.no_grad():
            m = t.from_numpy(mem[None].astype(np.float32))
            return self.dec(t.from_numpy(toks.astype(np.int32)), m, t.ones(1, len(mem))).double().numpy()


# ---------- Suche wie in EnglishLipReader.swift (Attention 0,9 + CTC-Präfix 0,1)

class CTCPrefix:
    def __init__(self, x, eos):
        self.x, self.eos = x, eos; n = len(x)
        r = np.full((n, 2), -np.inf); r[:, 1] = np.cumsum(x[:, 0])
        self.init = (r, 0.0)

    def extend(self, y, state, c):
        r, prev = state; x = self.x; n = len(x)
        rs = np.logaddexp(r[:, 0], r[:, 1])
        if c == self.eos: return rs[-1] - prev, None
        out = len(y) - 1
        rn = np.full((n, 2), -np.inf)
        if out == 0: rn[0, 0] = x[0, c]
        phi = r[:, 1].copy() if c == y[-1] else rs
        start = max(out, 1); psi = rn[start - 1, 0] if start - 1 < n else -np.inf
        for t in range(start, n):
            rn[t, 0] = np.logaddexp(rn[t-1, 0], phi[t-1]) + x[t, c]
            rn[t, 1] = np.logaddexp(rn[t-1, 0], rn[t-1, 1]) + x[t, 0]
            psi = np.logaddexp(psi, phi[t-1] + x[t, c])
        return psi - prev, (rn, psi)


def search(backend, frames, vocab, beam):
    eos = len(vocab) - 1
    x = (frames[:200] / 255.0 - MEAN) / STD
    mem, ctc = backend.encode(x)
    n = len(mem)
    scorer = CTCPrefix(ctc, eos)
    hyps = [([eos], 0.0, scorer.init)]; ended = []
    B = min(beam, backend.B)
    for _ in range(min(n, L - 1)):
        toks = np.full((backend.B, L), eos, np.int32)
        for k in range(backend.B):
            y = hyps[min(k, len(hyps) - 1)][0]; toks[k, :len(y)] = y
        lp = backend.decode(toks, mem)
        cands = []
        for k, (y, s, st) in enumerate(hyps):
            d = lp[k, len(y) - 1]
            for c in np.argsort(-d)[: int(1.5 * B)]:
                if c == 0: continue
                cs, nst = scorer.extend(y, st, int(c))
                cands.append((s + 0.9 * d[c] + 0.1 * cs, y + [int(c)], nst))
        cands.sort(key=lambda c: -c[0])
        hyps = []
        for s, y, st in cands[:B]:
            if y[-1] == eos: ended.append((s, y))
            else: hyps.append((y, s, st))
        if not hyps or (ended and max(e[0] for e in ended) >= max(h[1] for h in hyps)): break
    if not ended and hyps:
        h = max(hyps, key=lambda h: h[1]); ended.append((h[1], h[0] + [eos]))
    best = max(ended, key=lambda e: e[0])[1]
    return "".join(vocab[t] for t in best[1:] if 0 < t < eos).replace("▁", " ").strip().lower()


# ---------- Wortfehlerrate

def words(s):
    import re
    return re.sub(r"[^a-z0-9' ]+", " ", s.lower()).split()


def edits(a, b):
    d = list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(b) + 1):
            cur = d[j]
            d[j] = min(d[j] + 1, d[j-1] + 1, prev + (a[i-1] != b[j-1]))
            prev = cur
    return d[len(b)]


def load_gray(path):
    g = np.fromfile(path, np.uint8)
    return g.reshape(-1, 88, 88).astype(np.float64)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("folder", nargs="?")
    ap.add_argument("--models", nargs="*", default=[os.path.join(PROJECT, "OSKAR", "Resources", "LipReading")])
    ap.add_argument("--torch", action="store_true")
    ap.add_argument("--beam", type=int, default=40)
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    vocab = [l.rstrip("\n") for l in open(os.path.join(a.models[0], "avsr_vocab.txt"), encoding="utf8")]
    backends = [CoreMLBackend(m) for m in a.models] + ([TorchBackend(a.beam)] if a.torch or a.selftest else [])

    if a.selftest:  # Rechenabweichung zum PyTorch-Original auf einem glatten Kunstvideo
        rng = np.random.default_rng(0)
        base = rng.normal(0, 1, (8, 88, 88)).cumsum(0)
        frames = np.clip(128 + 20 * np.repeat(base, 10, 0)[:75], 0, 255)
        x = (frames / 255.0 - MEAN) / STD
        ref = backends[-1]
        re, rc = ref.encode(x)
        toks = np.full((ref.B, L), len(vocab) - 1, np.int32)
        rl = ref.decode(toks, re)
        for b in backends[:-1]:
            t = time.time(); e, c = b.encode(x); te = time.time() - t
            t = time.time(); l = b.decode(np.full((b.B, L), len(vocab) - 1, np.int32), e); td = time.time() - t
            agree = (c.argmax(1) == rc.argmax(1)).mean()
            print(f"{b.name}: Encoder max|Δ| {np.abs(e - re).max():.3f}, CTC-Top1 gleich {agree:.0%}, "
                  f"Decoder max|Δlogp| {np.abs(l[0, 0] - rl[0, 0]).max():.3f} · {te:.2f} s + {td:.2f} s/Schritt")
        return

    results = json.load(open(os.path.join(a.folder, "results.json")))
    aligns = sorted({os.path.basename(p).split("-", 1)[1][:-5] for p in glob.glob(os.path.join(a.folder, "*-*.gray"))})
    table = {}
    for b in backends:
        for al in aligns:
            err = tot = 0; t0 = time.time()
            for r in results:
                p = os.path.join(a.folder, f"{r['index']:02d}-{al}.gray")
                if not os.path.exists(p) or not r.get("reference"): continue
                hyp = search(b, load_gray(p), vocab, a.beam)
                ref = words(r["reference"]); err += edits(ref, words(hyp)); tot += len(ref)
                print(f"  [{b.name} · {al}] {r['reference']!r} → {hyp!r}")
            if tot:
                table[(b.name, al)] = (err / tot, time.time() - t0)
    print("\nWortfehlerrate (niedriger = besser):")
    for (bn, al), (wer, sec) in sorted(table.items(), key=lambda kv: kv[1][0]):
        print(f"  {wer:6.1%}  {bn:22s} {al:12s} ({sec:.0f} s)")


if __name__ == "__main__":
    main()
