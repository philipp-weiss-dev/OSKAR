"""Mischt den Ton: leises Tippen, Song (erst wie aus dem Gerät, dann offen), -14 LUFS, True Peak <= -1 dBTP.
Schnittstellen stehen in src/schnitt.json, Tastenzeiten in src/tasten.json."""
import json, pathlib
import numpy as np, soundfile as sf, pyloudnorm as pl
from scipy.signal import butter, sosfilt, resample_poly

R = pathlib.Path(__file__).resolve().parent.parent
c = json.loads((R / "src/schnitt.json").read_text())
tasten = json.loads((R / "src/tasten.json").read_text())
x, sr = sf.read(R / "assets/song.wav"); assert sr == 48000
N = int(c["laenge"] * sr); out = np.zeros((N, 2))

# Song: eine Kürzung auf dem Taktraster, 20 ms überblendet
n = int(.02 * sr); r = np.linspace(0, np.pi / 2, n)[:, None]
p = int(c["songStart"] * sr); a = x[:int(c["songRaus"] * sr) + n].copy(); a[-n:] *= np.cos(r)
out[p:p + len(a)] += a
q = p + int(c["songRaus"] * sr); b = x[int(c["songRein"] * sr):][:N - q].copy(); b[:n] *= np.sin(r)
out[q:q + len(b)] += b
f = int(3 * sr); out[-f:] *= np.cos(np.linspace(0, np.pi / 2, f))[:, None]
out *= 10 ** ((-14 - pl.Meter(sr).integrated_loudness(out)) / 20)

# Klangöffnung: schmal, mono, gefiltert -> voll und breit
t = np.arange(N) / sr; k = np.clip((t - c["offenVon"]) / (c["offenBis"] - c["offenVon"]), 0, 1); k = (k * k * (3 - 2 * k))[:, None]
mono = np.repeat(out.mean(1, keepdims=True), 2, 1)
klein = sosfilt(butter(2, [350, 2600], "band", fs=sr, output="sos"), mono, axis=0) * .5
out = klein * np.cos(k * np.pi / 2) + out * np.sin(k * np.pi / 2)

# Tippen: kurzes, weiches Rauschen mit tiefem Anschlag, jede Taste leicht anders
g = np.random.default_rng(7); L = int(.045 * sr); tt = np.arange(L) / sr
for i, s in enumerate(tasten):
    laut = .011 * (1.5 if i == len(tasten) - 1 else 1) * g.uniform(.75, 1.15)
    k1 = sosfilt(butter(2, [900, 4200], "band", fs=sr, output="sos"), g.standard_normal(L)) * np.exp(-tt * 190)
    k2 = np.sin(2 * np.pi * g.uniform(150, 190) * tt) * np.exp(-tt * 110) * .5
    j = int(s * sr); pan = g.uniform(.45, .55); m = (k1 + k2) * laut * 2
    out[j:j + L] += np.stack([m * (1 - pan), m * pan], 1)

def tp(y): return 20 * np.log10(np.abs(resample_poly(y, 4, 1, axis=0)).max())
m = pl.Meter(sr)
for _ in range(3): out *= 10 ** ((-14 - m.integrated_loudness(out)) / 20)
if tp(out) > -1.2:  # sanfter Begrenzer mit 3 ms Vorlauf
    from scipy.ndimage import minimum_filter1d, gaussian_filter1d
    z = 10 ** (-1.4 / 20); pk = np.abs(out).max(1); gr = np.minimum(1, z / np.maximum(pk, 1e-9)); w = int(.006 * sr)
    out *= gaussian_filter1d(minimum_filter1d(gr, w), w / 6)[:, None]
(R / "public").mkdir(exist_ok=True); sf.write(R / "public/ton.wav", out, sr, subtype="PCM_24")
print(f"Länge {len(out)/sr:.3f} s | {m.integrated_loudness(out):.1f} LUFS | True Peak {tp(out):.1f} dBTP | vor dem Song max {np.abs(out[:int(c['songStart']*sr)]).max():.4f}")
