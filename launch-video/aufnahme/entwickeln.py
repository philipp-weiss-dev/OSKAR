#!/usr/bin/env python3
"""entwickeln.py – schneidet die Rohaufnahmen nach aufnahme/auswahl.json und legt sie mit festen 60 Bildern/s in public/szenen ab.
Zeiten in auswahl.json sind Sekunden nach einer Marke im Protokoll (z. B. „senden“)."""
import json, os, pathlib, re, subprocess, sys
H = pathlib.Path(__file__).resolve().parent; P = H.parent
D = pathlib.Path(os.environ.get("DREH", pathlib.Path.home() / "OSKARDreh")); FF = os.environ.get("FFMPEG", str(pathlib.Path.home() / "OSKARFilm/ff"))

# Jedes Bild bekommt genau einen Platz im 60er-Raster; nur echte Lücken werden gefüllt. Sonst ruckelt es durch doppelte und verworfene Bilder.
GLEICH = "settb=1/60000,setpts='if(eq(N,0),0,PREV_OUTPTS+1000*max(1,round((PTS-PREV_INPTS)*60/60000)))',fps=60:start_time=0"

def log(take):
    null = float(re.search(r"KAMERA (\d+\.\d+)", (D / f"roh/{take}.cam").read_text())[1])
    z = [(float(m[1]) - null, m[2]) for m in re.finditer(r"REGIE (\d+\.\d+) (.*)", (D / f"roh/{take}.log").read_text())]
    return null, z
def marke(z, name, n=0): return [t for t, s in z if s.startswith(name)][n]

def flackern(f):
    """Einzelne veraltete Bilder: Davor und danach passt zusammen, nur das Bild selbst nicht."""
    import numpy as np
    r = subprocess.run([FF, "-v", "error", "-i", str(f), "-vf", "scale=960:540:flags=area,format=gray", "-f", "rawvideo", "-"], capture_output=True).stdout
    v = np.frombuffer(r, np.uint8).reshape(-1, 540, 960).astype(np.float32); m = lambda i, j: float(np.abs(v[i] - v[j]).mean())
    return [i for i in range(1, len(v) - 1) if min(m(i - 1, i), m(i, i + 1)) > .08 and m(i - 1, i + 1) < .6 * min(m(i - 1, i), m(i, i + 1))]

def glaetten(f):
    for _ in range(3):
        weg = flackern(f)
        if not weg: return
        neu = f.with_name(f.stem + "_neu.mp4")
        subprocess.run([FF, "-v", "error", "-y", "-i", str(f), "-vf", "select='not(" + "+".join(f"eq(n,{i})" for i in weg[:60]) + ")',fps=60", "-an", "-map_metadata", "-1",
                        "-c:v", "libx264", "-preset", "fast", "-crf", "10", "-g", "30", "-pix_fmt", "yuv420p", str(neu)], check=True)
        neu.replace(f); print(f"  {f.stem}: {len(weg)} flackernde Bilder entfernt")

if __name__ == "__main__":
    wahl = json.loads((H / "auswahl.json").read_text()); (P / "public/szenen").mkdir(parents=True, exist_ok=True)
    for name, w in wahl.items():
        if sys.argv[1:] and name not in sys.argv[1:]: continue
        _, z = log(w["aufnahme"]); a = marke(z, w["marke"], w.get("nr", 0)) + w["ab"]
        aus = P / f"public/szenen/{name}.mp4"
        subprocess.run([FF, "-v", "error", "-y", "-ss", f"{max(0, a - 1):.3f}", "-i", str(D / f"roh/{w['aufnahme']}.mov"), "-vf", GLEICH + f",trim=start={min(1, a):.3f}:duration={w['dauer']},setpts=PTS-STARTPTS",
                        "-an", "-map_metadata", "-1", "-c:v", "libx264", "-preset", "fast", "-crf", "12", "-g", "30", "-pix_fmt", "yuv420p", str(aus)], check=True)
        print(f"{name}: {w['aufnahme']} ab {a:.2f} s, {w['dauer']} s")
        glaetten(aus)
