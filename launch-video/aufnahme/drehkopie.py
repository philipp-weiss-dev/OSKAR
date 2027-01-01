#!/usr/bin/env python3
"""Richtet eine Drehkopie von OSKAR ein: eigener, leerer Einstellungsspeicher, keine Mitteilungen,
Schlüsselbund nur lesend. Der Produktcode im Projekt bleibt unverändert.

Aufruf: drehkopie.py <Ordner der Kopie>"""
import pathlib, re, shutil, sys

app = pathlib.Path(sys.argv[1]).resolve()
here = pathlib.Path(__file__).resolve().parent
assert "Documents" not in app.parts, "Nur auf eine Kopie anwenden, nie auf das Projekt"
src = app / "OSKAR"

def edit(path, pairs):
    p = src / path
    t = p.read_text()
    for a, b in pairs:
        if b in t: continue
        assert a in t, f"{path}: Stelle fehlt: {a[:60]}"
        t = t.replace(a, b, 1)
    p.write_text(t)

shutil.copy(here / "Regie.swift", src / "App" / "Regie.swift")
for p in src.rglob("*.swift"):
    if p.name == "Regie.swift": continue
    t = old = p.read_text()
    t = t.replace("UserDefaults.standard", "UserDefaults.dreh").replace("UserDefaults { .standard }", "UserDefaults { .dreh }")
    t = t.replace("UNUserNotificationCenter.current()", "StummeMitteilungen.current()")
    if t != old: p.write_text(t)

edit("App/Settings.swift", [
    ("static func set(_ key: String, _ value: String) {\n", "static func set(_ key: String, _ value: String) {\n        guard key == \"spotifyRefreshToken\", !value.isEmpty else { return } // Dreh: nur lesen\n")])
edit("Services/SpotifyAuth.swift", [("func logout() {\n", "func logout() {\n        return // Dreh: nie abmelden\n")])
edit("App/AppModel.swift", [
    ("        HaruServer.cleanUpOrphans()\n", "        // Dreh: fremde Prozesse in Ruhe lassen\n"),
    ("        CallDevices.restoreInput()\n", "        // Dreh: Mikrofon nicht anfassen\n")])
edit("App/OSKARApp.swift", [
    ("                .onAppear {\n                    model.onLaunch()", "                .defaultAppStorage(.dreh)\n                .onAppear {\n                    Regie.vorbereiten()\n                    model.onLaunch()\n                    Regie.start(model)")])
edit("UI/RootView.swift", [
    ("        .contentShape(Rectangle())\n        .simultaneousGesture(swipe)",
     "        .onReceive(NotificationCenter.default.publisher(for: .regie)) { n in\n"
     "            guard let (k, v) = n.object as? (String, String) else { return }\n"
     "            switch k {\n"
     "            case \"feld\": showInput = true; inputFocused = true\n"
     "            case \"zu\": inputFocused = false; showInput = false\n"
     "            case \"taste\": input += v\n"
     "            case \"senden\": submit()\n"
     "            case \"wecker\": showSafeWake = true\n"
     "            case \"weckerzu\": showSafeWake = false\n"
     "            default: break\n"
     "            }\n"
     "        }\n"
     "        .contentShape(Rectangle())\n        .simultaneousGesture(swipe)")])
print("Drehkopie bereit:", app)
