"""Merge region folders into NetworkMarks.json.

python3 -I merge_marks.py MARKS_JSON REGIONS_DIR ALIASES_SWIFT OUT_JSON STATS_JSON [--exclude key,key]
"""
import gzip
import json
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

marks_path, regions_dir, aliases_swift, out_path, stats_path = sys.argv[1:6]
exclude = set()
if "--exclude" in sys.argv:
    exclude = set(sys.argv[sys.argv.index("--exclude") + 1].split(","))
here = Path(__file__).resolve().parent
REGIONS = ["us", "canada", "uk", "anz", "europe", "asialatam"]


def match_key(name):
    s = unicodedata.normalize("NFKD", name)
    s = "".join(c for c in s if not unicodedata.combining(c)).lower()
    return re.sub(r"[^a-z0-9+]", "", s)


existing = json.load(open(marks_path))
swift = open(aliases_swift).read()
alias_block = swift[swift.index("private static let aliases"):]
alias_block = alias_block[: alias_block.index("]\n")]
swift_aliases = dict(re.findall(r'"([^"]+)":\s*"([^"]+)"', alias_block))

out = {k: dict(v) for k, v in existing.items()}
stats = {"marks": [], "problems": []}
for k, v in existing.items():
    stats["marks"].append({"key": k, "region": "bundled", "bytes": len(v["xml"].encode()), "aspect": v["aspect"]})

name_owner = {n: ("swift-alias", k) for n, k in swift_aliases.items()}

for region in REGIONS:
    folder = Path(regions_dir) / region
    manifest = folder / "manifest.json"
    if not manifest.exists():
        stats["problems"].append(f"{region}: no manifest")
        continue
    for entry in json.load(open(manifest)):
        key = entry["key"]
        if key in exclude:
            continue
        if not re.fullmatch(r"[a-z0-9]+", key):
            stats["problems"].append(f"{region}/{key}: bad key")
            continue
        if key in out:
            stats["problems"].append(f"{region}/{key}: key already used")
            continue
        src = folder / "out" / f"{key}.svg"
        if not src.exists():
            stats["problems"].append(f"{region}/{key}: missing svg")
            continue
        raw = src.read_text()
        res = subprocess.run(
            ["npx", "-y", "svgo@3.3.2", "--quiet", "--config", str(here / "svgo.final.cjs"), "-i", "-", "-o", "-"],
            input=raw, capture_output=True, text=True,
        )
        xml = res.stdout.strip() if res.returncode == 0 and res.stdout.strip() else raw
        vb = re.search(r'viewBox="([^"]+)"', xml)
        if not vb:
            stats["problems"].append(f"{region}/{key}: no viewBox")
            continue
        x, y, w, h = map(float, re.split(r"[\s,]+", vb.group(1).strip()))
        if "__INK__" not in xml:
            stats["problems"].append(f"{region}/{key}: no ink")
            continue
        names = []
        for n in [entry.get("display", "")] + list(entry.get("tmdbNames", [])):
            if n and n not in names:
                names.append(n)
        kept = []
        for n in names:
            mk = match_key(n)
            if not mk:
                continue
            owner = name_owner.get(mk)
            if owner and owner[1] != key:
                stats["problems"].append(f"{region}/{key}: name '{n}' already maps to {owner[1]} ({owner[0]}); dropped")
                continue
            name_owner[mk] = (region, key)
            kept.append(n)
        if not kept:
            stats["problems"].append(f"{region}/{key}: no usable names")
            continue
        out[key] = {"aspect": round(w / h, 4), "xml": xml, "names": kept}
        stats["marks"].append({
            "key": key, "region": region, "bytes": len(xml.encode()), "rawBytes": len(raw.encode()),
            "aspect": w / h, "display": entry.get("display"), "country": entry.get("country"),
            "names": kept, "source": entry.get("sourceURL"), "filePage": entry.get("filePage"),
            "license": entry.get("license"),
        })
    skipped = folder / "skipped.json"
    if skipped.exists():
        stats.setdefault("skipped", {})[region] = json.load(open(skipped))

body = json.dumps(dict(sorted(out.items())), separators=(",", ":"), ensure_ascii=False)
Path(out_path).write_text(body)
stats["jsonBytes"] = len(body.encode())
stats["jsonGzipBytes"] = len(gzip.compress(body.encode(), 9))
stats["oldJsonBytes"] = Path(marks_path).stat().st_size
stats["oldJsonGzipBytes"] = len(gzip.compress(Path(marks_path).read_bytes(), 9))
Path(stats_path).write_text(json.dumps(stats, indent=1, ensure_ascii=False))
print(f"{len(out)} marks, {stats['jsonBytes']} bytes, gzip {stats['jsonGzipBytes']}; problems: {len(stats['problems'])}")
for p in stats["problems"]:
    print(" -", p)
