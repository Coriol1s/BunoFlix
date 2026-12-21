#!/usr/bin/env python3
"""Adds a release to altstore/source.json. Usage: update_source.py VERSION IPA_PATH DOWNLOAD_URL"""
import json, os, sys, datetime

version, ipa, url = sys.argv[1:4]
size_override = int(sys.argv[4]) if len(sys.argv) > 4 and sys.argv[4] else None
bundle = sys.argv[5] if len(sys.argv) > 5 else "org.moonfin.app"
swift = bundle != "org.moonfin.app"
path = os.path.join(os.path.dirname(__file__), "source.json")
src = json.load(open(path))
raw = "https://raw.githubusercontent.com/Coriol1s/BunoFlix/main"
entry = {
    "version": version,
    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "size": size_override if size_override is not None else os.path.getsize(ipa),
    "downloadURL": url,
    "localizedDescription": "Built from the latest source on GitHub.",
    "minOSVersion": "18.0" if swift else "15.0",
}
app = next((a for a in src["apps"] if a["bundleIdentifier"] == bundle), None)
if app is None and swift:
    app = {
        "name": "BunoFlix Swift",
        "bundleIdentifier": bundle,
        "developerName": "Coriol1s",
        "subtitle": "BunoFlix, rebuilt natively in Swift",
        "localizedDescription": "The native Swift BunoFlix: Liquid Glass design, Ask Buno, Moonbase, recommendation rows, Seerr, Trakt and Simkl.",
        "iconURL": raw + "/assets/branding/icon-1024.png",
        "tintColor": "#3B8BFF",
        "screenshotURLs": [],
        "versions": [],
    }
    src["apps"].append(app)
if app is None:
    app = {
        "name": "BunoFlix",
        "bundleIdentifier": "org.moonfin.app",
        "developerName": "Coriol1s",
        "subtitle": "A personal Jellyfin client",
        "localizedDescription": "A personal Jellyfin client with its own recommendation rows, Trakt history, and direct Seerr, Radarr and Sonarr support.",
        "iconURL": raw + "/assets/branding/icon-1024.png",
        "tintColor": "#C9A27A",
        "screenshotURLs": [],
        "versions": [],
    }
    src["apps"].append(app)
app["versions"].insert(0, entry)
app["versions"] = [v for v in app["versions"] if v.get("size", 0) >= 1_000_000][:10]
# Legacy keys for older AltStore builds.
for k in ("version", "versionDate", "size", "downloadURL"):
    app.pop(k, None)
app.update({"version": entry["version"], "versionDate": entry["date"],
            "size": entry["size"], "downloadURL": entry["downloadURL"]})
json.dump(src, open(path, "w"), indent=2)
open(path, "a").write("\n")
