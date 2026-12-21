"""Download every region's pending Commons files, slowly, in one process.

python3 -I download_pending.py REGION [REGION ...]

Reads REGION/pending.txt (key, File:name, display, tmdbNames). Waits out
any Wikimedia block, looks up URLs and licenses 50 titles per API call,
skips non-free and attribution licenses, then downloads one file every
15 seconds to REGION/raw/KEY/source.svg. Writes REGION/downloaded.json.
"""
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
BLOCK = HERE / ".fetch.blocked_until"
UA = "NavigatorLogoFetch/1.0 (https://github.com/AyaanZaveri/navigator)"
GAP = 5
FREE = ("public domain", "pd", "cc0")


def wait_block():
    while BLOCK.exists():
        left = float(BLOCK.read_text()) - time.time()
        if left <= 0:
            break
        print(f"waiting {int(left) + 30} s for the Wikimedia block", flush=True)
        time.sleep(left + 30)


def get(url):
    for _ in range(4):
        wait_block()
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=60) as r:
                time.sleep(GAP)
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 429:
                retry = int(e.headers.get("Retry-After", "600") or 600)
                BLOCK.write_text(str(time.time() + retry))
                print(f"429, blocked {retry} s", flush=True)
                continue
            print(f"HTTP {e.code} for {url}", flush=True)
            time.sleep(GAP)
            return None
        except Exception as e:
            print(f"error {e} for {url}", flush=True)
            time.sleep(GAP)
    return None


for region in sys.argv[1:]:
    folder = HERE / region
    rows = []
    for line in (folder / "pending.txt").read_text().splitlines():
        parts = line.split("\t")
        if len(parts) >= 2 and parts[1].startswith("File:"):
            rows.append(parts + [""] * (4 - len(parts)))
    results = {}
    for i in range(0, len(rows), 50):
        chunk = rows[i:i + 50]
        titles = "|".join(r[1] for r in chunk)
        api = ("https://commons.wikimedia.org/w/api.php?action=query&format=json&prop=imageinfo"
               "&iiprop=url|extmetadata&iiextmetadatafilter=LicenseShortName|License&titles=" + urllib.parse.quote(titles))
        body = get(api)
        if not body:
            continue
        data = json.loads(body)
        norm = {n["from"]: n["to"] for n in data["query"].get("normalized", [])}
        pages = {p["title"]: p for p in data["query"]["pages"].values()}
        for r in chunk:
            page = pages.get(norm.get(r[1], r[1]))
            if not page or "imageinfo" not in page:
                results[r[0]] = {"file": r[1], "status": "missing on Commons"}
                continue
            info = page["imageinfo"][0]
            meta = info.get("extmetadata", {})
            lic = meta.get("LicenseShortName", {}).get("value", "")
            code = meta.get("License", {}).get("value", "")
            results[r[0]] = {"file": r[1], "url": info["url"], "filePage": info.get("descriptionurl"),
                             "license": lic, "licenseCode": code, "display": r[2], "tmdbNames": r[3]}
    for key, res in results.items():
        if "url" not in res:
            continue
        lic = (res["license"] + " " + res["licenseCode"]).lower()
        if not any(f in lic for f in FREE) or "cc-by" in lic or "cc by" in lic:
            res["status"] = f"skipped: license {res['license']}"
            print(f"{region}/{key}: {res['status']}", flush=True)
            continue
        body = get(res["url"])
        head = (body or b"")[:400].lower()
        if body and (b"<svg" in head or head.startswith(b"<?xml")) and b"wikimedia error" not in head:
            out = folder / "raw" / key / "source.svg"
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_bytes(body)
            res["status"] = "downloaded"
        else:
            res["status"] = "download failed"
        print(f"{region}/{key}: {res['status']} ({res['license']})", flush=True)
    (folder / "downloaded.json").write_text(json.dumps(results, indent=1, ensure_ascii=False))
print("done", flush=True)
