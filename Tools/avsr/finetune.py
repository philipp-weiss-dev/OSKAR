"""Passt Auto-AVSR an die eigenen Lippen an (Feinabstimmung auf eigenen, lautlos gesprochenen Aufnahmen).

Daten: Ordner aus OSKAR (Messung „LipEval/…“ oder Trainingsaufnahmen „LipTrain/…“), je mit
  results.json  – [{index, reference}]   und   NN-<ausrichtung>.gray – Mundbilder 88×88, 25 Bilder/s
Alle gespeicherten Ausrichtungen einer Aufnahme werden beim Training als Varianten genutzt (natürliche Augmentierung).

Aufruf (aus dem Projektordner, rechnet auf der Mac-GPU):
  Vendor/MultiVSR/.venv/bin/python Tools/avsr/finetune.py --train <ordner> [<ordner> …] --eval <ordner> \\
      [--epochs 8] [--lr 3e-5] [--freeze decoder] [--out Vendor/AutoAVSR/weights/personal.pt]

Danach: Tools/avsr/convert.py --weights <out> (siehe README).
"""
import argparse, glob, json, math, os, random, re, sys, time
import numpy as np
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.abspath(os.path.join(HERE, "..", ".."))
ROOT = os.path.join(PROJECT, "Vendor", "AutoAVSR")
sys.path.insert(0, ROOT); sys.path.insert(0, HERE)
from espnet.nets.pytorch_backend.e2e_asr_conformer import E2E
import sentencepiece
import evaluate as ev

MEAN, STD = 0.421, 0.165


# ---------- Daten

def normalize(text):
    return re.sub(r"\s+", " ", re.sub(r"[^A-Z0-9' ]+", " ", text.upper().replace("’", "'"))).strip()


class Tokenizer:
    def __init__(self):
        sp = os.path.join(ROOT, "spm", "unigram")
        self.spm = sentencepiece.SentencePieceProcessor(model_file=os.path.join(sp, "unigram5000.model"))
        self.ids = {}
        for line in open(os.path.join(sp, "unigram5000_units.txt"), encoding="utf8"):
            u, i = line.split()
            self.ids[u] = int(i)
        self.vocab = ["<blank>"] + list(self.ids) + ["<eos>"]

    def __call__(self, text):
        return [self.ids.get(p, self.ids["<unk>"]) for p in self.spm.EncodeAsPieces(normalize(text))]


def load(folders, alignments=None, exclude=()):
    """→ Liste (frames uint8 [T,88,88], text, ordner, index, ausrichtung)."""
    items = []
    for f in folders:
        res = json.load(open(os.path.join(f, "results.json")))
        for r in res:
            ref = r.get("reference", "")
            if not ref or normalize(ref) in exclude: continue
            for p in sorted(glob.glob(os.path.join(f, f"{r['index']:02d}-*.gray"))):
                al = os.path.basename(p)[3:-5]
                if alignments and al not in alignments: continue
                g = np.fromfile(p, np.uint8).reshape(-1, 88, 88)
                if len(g) >= 10: items.append((g, ref, f, r["index"], al))
    return items


def augment(g):
    """Wie das Auto-AVSR-Training: zufällig verschobener Ausschnitt (±4 px) und Zeitmaske; dazu leichte Helligkeit."""
    T = len(g)
    x = np.pad(g.astype(np.float32), ((0, 0), (4, 4), (4, 4)), mode="edge")
    dx, dy = random.randint(0, 8), random.randint(0, 8)
    x = x[:, dy:dy + 88, dx:dx + 88]
    x = x * random.uniform(0.85, 1.15) + random.uniform(-12, 12)
    # Zeitmaske: pro 25 Bilder ein Stück bis 10 Bilder durch den Mittelwert ersetzen (AdaptiveTimeMask(10, 25))
    for _ in range(max(1, T // 25)):
        w = random.randint(0, min(10, T // 4))
        s = random.randint(0, max(0, T - w))
        x[s:s + w] = x.mean()
    return np.clip(x, 0, 255)


def batchify(items, tok, device, train):
    xs = [augment(g) if train else g.astype(np.float32) for g, *_ in items]
    T = max(len(x) for x in xs)
    x = np.zeros((len(xs), T, 1, 88, 88), np.float32)
    for i, v in enumerate(xs): x[i, :len(v), 0] = (v / 255.0 - MEAN) / STD
    lengths = torch.tensor([len(v) for v in xs])
    labels = [tok(t) for _, t, *_ in items]
    L = max(len(l) for l in labels)
    y = torch.full((len(labels), L), -1, dtype=torch.long)
    for i, l in enumerate(labels): y[i, :len(l)] = torch.tensor(l)
    return torch.from_numpy(x).to(device), lengths.to(device), y.to(device)


# ---------- Auswertung mit der gleichen Suche wie in OSKAR

class ModelBackend:
    def __init__(self, model, device, beam):
        self.m, self.dev, self.B = model, device, beam

    @torch.no_grad()
    def encode(self, x):
        m = self.m
        v = torch.from_numpy(x[None, :, None].astype(np.float32)).to(self.dev)
        h, _ = m.encoder(m.proj_encoder(m.frontend(v)), None)
        ctc = torch.log_softmax(m.ctc.ctc_lo(h), dim=-1)
        self._mem = h
        return h[0].float().cpu().double().numpy(), ctc[0].float().cpu().double().numpy()

    @torch.no_grad()
    def decode(self, toks, mem):
        d = self.m.decoder
        t = torch.from_numpy(toks).long().to(self.dev)
        L = t.size(1)
        causal = torch.tril(torch.ones(L, L, dtype=torch.bool, device=self.dev)).unsqueeze(0)
        memory = self._mem.expand(t.size(0), -1, -1)
        x = d.embed(t)
        for layer in d.decoders:
            x, _, _, _ = layer(x, causal, memory, None)
        return torch.log_softmax(d.output_layer(d.after_norm(x)), dim=-1).float().cpu().double().numpy()


def wer(model, items, vocab, device, beam, show=False):
    model.eval()
    backend = ModelBackend(model, device, beam)
    err = tot = 0
    for g, ref, *_ in items:
        hyp = ev.search(backend, g.astype(np.float64), vocab, beam)
        r = ev.words(ref); err += ev.edits(r, ev.words(hyp)); tot += len(r)
        if show: print(f"    {ref!r} → {hyp!r}")
    return err / max(1, tot)


# ---------- Training

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--train", nargs="+", required=True)
    ap.add_argument("--eval", nargs="*", default=[])
    ap.add_argument("--eval-align", default="fourPoint")
    ap.add_argument("--exclude-eval-sentences", action="store_true",
                    help="Sätze der Prüfmenge nicht trainieren (ehrliche Messung für freies Lesen)")
    ap.add_argument("--epochs", type=int, default=8)
    ap.add_argument("--lr", type=float, default=3e-5)
    ap.add_argument("--batch", type=int, default=4)
    ap.add_argument("--freeze", choices=["none", "decoder", "encoder-top"], default="decoder")
    ap.add_argument("--beam", type=int, default=10)
    ap.add_argument("--weights", default=os.path.join(ROOT, "weights", "pytorch_model.pt"))
    ap.add_argument("--out", default=os.path.join(ROOT, "weights", "personal.pt"))
    ap.add_argument("--seed", type=int, default=0)
    a = ap.parse_args()
    random.seed(a.seed); np.random.seed(a.seed); torch.manual_seed(a.seed)
    device = "mps" if torch.backends.mps.is_available() else "cpu"

    tok = Tokenizer()
    vocab = tok.vocab
    evals = load(a.eval, alignments=[a.eval_align])
    exclude = {normalize(t) for _, t, *_ in evals} if a.exclude_eval_sentences else set()
    train = load(a.train, exclude=exclude)
    print(f"Training: {len(train)} Clips ({len({(f, i) for _, _, f, i, _ in train})} Aufnahmen), Prüfung: {len(evals)} · {device}")

    model = E2E(len(vocab), "video")
    sd = torch.load(a.weights, map_location="cpu"); sd = sd.get("state_dict", sd)
    model.load_state_dict({k[6:] if k.startswith("model.") else k: v for k, v in sd.items()})
    model.to(device)

    if evals:
        t = time.time(); w0 = wer(model, evals, vocab, device, a.beam, show=True)
        print(f"Vorher: WER {w0:.1%} ({time.time() - t:.0f} s)", flush=True)

    for p in model.parameters(): p.requires_grad = True
    if a.freeze in ("decoder", "encoder-top"):
        for p in model.decoder.parameters(): p.requires_grad = False
    if a.freeze == "encoder-top":  # nur Frontend (ResNet) und untere Conformer-Schichten – das Sehen, nicht die Sprache
        for layer in model.encoder.encoders[6:]:
            for p in layer.parameters(): p.requires_grad = False
    params = [p for p in model.parameters() if p.requires_grad]
    print(f"Trainierbar: {sum(p.numel() for p in params) / 1e6:.0f} M Parameter")
    opt = torch.optim.AdamW(params, lr=a.lr, weight_decay=0.01, betas=(0.9, 0.98))
    steps = a.epochs * math.ceil(len(train) / a.batch)
    warm = max(1, steps // 10)
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min(1, (s + 1) / warm) * 0.5 * (1 + math.cos(math.pi * min(1, s / steps))))

    for ep in range(a.epochs):
        model.train()
        # BatchNorm im ResNet-Frontend auf den gelernten Statistiken lassen (kleine Stapel würden sie verzerren)
        for mod in model.modules():
            if isinstance(mod, torch.nn.modules.batchnorm._BatchNorm): mod.eval()
        random.shuffle(train)
        t = time.time(); losses = []
        for i in range(0, len(train), a.batch):
            x, lengths, y = batchify(train[i:i + a.batch], tok, device, train=True)
            loss, lc, la, acc = model(x, lengths, y)
            opt.zero_grad(); loss.backward()
            torch.nn.utils.clip_grad_norm_(params, 5.0)
            opt.step(); sched.step()
            losses.append(loss.item())
        msg = f"Epoche {ep + 1}/{a.epochs}: Verlust {np.mean(losses):.2f} ({time.time() - t:.0f} s)"
        if evals and (ep + 1 == a.epochs or (ep + 1) % 2 == 0):
            w = wer(model, evals, vocab, device, a.beam)
            msg += f" · WER {w:.1%}"
        print(msg, flush=True)

    # Gespeichert wird immer der Endstand – nicht die beste Epoche auf der Prüfmenge (sonst wäre die Messung geschönt)
    state = {k: v.detach().cpu() for k, v in model.state_dict().items()}
    if evals:
        print("Nachher:"); w1 = wer(model, evals, vocab, device, a.beam, show=True)
        print(f"Nachher: WER {w1:.1%}", flush=True)
    torch.save(state, a.out)
    print("gespeichert", a.out)


if __name__ == "__main__":
    main()
