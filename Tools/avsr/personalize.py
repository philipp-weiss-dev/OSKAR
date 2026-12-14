"""Persönliches Lippenlese-Modell: trainiert auf allen eigenen Aufnahmen, prüft ehrlich und exportiert nach Core ML.

Startet OSKAR auf dem Mac (Einstellungen → Lautlos sprechen → Auf meine Lippen anpassen), lässt sich aber auch
direkt aufrufen:
  Vendor/MultiVSR/.venv/bin/python Tools/avsr/personalize.py [--data "~/Library/Application Support/OSKAR"]

Ablauf
1. Training: alle Trainingsaufnahmen (LipTrain/*) plus Messungen (LipEval/*), immer vom Originalmodell aus –
   so schaukeln sich keine Fehler über mehrere Runden auf.
2. Prüfung: die Messungen (LipEval/*, Ausrichtung 4 Punkte). Deren Sätze werden NICHT trainiert, damit die
   Wortfehlerrate zeigt, wie gut OSKAR unbekannte Sätze liest.
3. Export: FP32-Core-ML nach <data>/PersonalLipModel/new/ plus report.json. OSKAR übernimmt das Modell nur,
   wenn es besser ist als das Original.

Ausgabezeilen mit „FORTSCHRITT:“ zeigt OSKAR als Stand an.
"""
import argparse, glob, json, os, re, shutil, signal, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.abspath(os.path.join(HERE, "..", ".."))
PY = sys.executable


CHILD = None


def stop(signum, frame):  # OSKAR bricht ab → laufendes Training mit beenden
    if CHILD and CHILD.poll() is None: CHILD.terminate()
    sys.exit(143)


signal.signal(signal.SIGTERM, stop)


def say(msg):
    print("FORTSCHRITT: " + msg, flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default=os.path.expanduser("~/Library/Application Support/OSKAR"))
    ap.add_argument("--epochs", type=int, default=6)
    ap.add_argument("--lr", type=float, default=3e-5)
    a = ap.parse_args()

    train = sorted(glob.glob(os.path.join(a.data, "LipTrain", "*", "results.json")))
    evals = sorted(glob.glob(os.path.join(a.data, "LipEval", "*", "results.json")))
    train = [os.path.dirname(p) for p in train]
    evals = [os.path.dirname(p) for p in evals]
    n_train = sum(len(json.load(open(os.path.join(d, "results.json")))) for d in train)
    if n_train < 20:
        say(f"Zu wenig Trainingsaufnahmen ({n_train}) – bitte mindestens 20 Sätze aufnehmen.")
        sys.exit(2)
    out = os.path.join(a.data, "PersonalLipModel")
    work = os.path.join(out, "new")
    shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    weights = os.path.join(work, "personal.pt")

    say(f"Trainiere auf {n_train} Aufnahmen (prüfe an {len(evals)} Messung(en)) …")
    env = dict(os.environ, PYTORCH_ENABLE_MPS_FALLBACK="1", PYTHONUNBUFFERED="1")
    cmd = [PY, os.path.join(HERE, "finetune.py"), "--train", *train, *evals, "--epochs", str(a.epochs),
           "--lr", str(a.lr), "--out", weights]
    if evals: cmd += ["--eval", *evals, "--exclude-eval-sentences"]
    before = after = None
    t0 = time.time()
    global CHILD
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env, cwd=PROJECT) as p:
        CHILD = p
        for line in p.stdout:
            line = line.rstrip()
            if m := re.match(r"Vorher: WER ([\d.]+)%", line):
                before = float(m.group(1)) / 100; say(f"Original: {m.group(1)} % Wortfehler – trainiere …")
            elif m := re.match(r"Nachher: WER ([\d.]+)%", line):
                after = float(m.group(1)) / 100
            elif line.startswith("Epoche"):
                say(line)
            elif "Error" in line or "Traceback" in line:
                print(line, flush=True)
        if p.wait() != 0:
            say("Training fehlgeschlagen."); sys.exit(1)

    say("Exportiere das persönliche Modell (Core ML, volle Genauigkeit) …")
    r = subprocess.run([PY, os.path.join(HERE, "convert.py"), "--precision", "fp32", "--weights", weights, "--out", work],
                       capture_output=True, text=True, cwd=PROJECT)
    if r.returncode != 0 or not os.path.exists(os.path.join(work, "AVSREncoder.mlpackage")):
        print(r.stderr[-2000:]); say("Export fehlgeschlagen."); sys.exit(1)
    os.remove(weights)  # ~1 GB; das Core-ML-Modell reicht

    report = {"date": time.strftime("%Y-%m-%dT%H:%M:%S"), "recordings": n_train, "evalSets": len(evals),
              "werBefore": before, "werAfter": after, "minutes": round((time.time() - t0) / 60, 1)}
    json.dump(report, open(os.path.join(work, "report.json"), "w"))
    if before is not None and after is not None:
        say(f"Fertig: {before:.0%} → {after:.0%} Wortfehler bei unbekannten Sätzen.")
    else:
        say("Fertig (ohne Messung geprüft).")


if __name__ == "__main__":
    main()
