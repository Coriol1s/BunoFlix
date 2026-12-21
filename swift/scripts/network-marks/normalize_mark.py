"""Convert a source logo SVG into Navigator's monochrome network mark format.

Usage (run from any directory):
  uvx --with picosvg python -I normalize_mark.py SOURCE.svg OUT_DIR KEY \
      [--surface '#ffffff,#fefefe'] [--drop '#f2f2f2'] [--ink-only]

Output:
  OUT_DIR/KEY.svg   paths only, fill="__INK__" or fill="__SURFACE__",
                    viewBox trimmed to the drawn bounds.
  OUT_DIR/KEY.png   a preview: ink #000 and surface #ddd on a #ddd tile,
                    so knockouts read the way the app draws them.

Color rules, applied to each filled path after picosvg flattens the file:
  --drop     colors whose paths are removed (for example a background box
             you do not want).
  --surface  colors that become knockouts (drawn in the tile color over ink).
             Default: pure white (#fff / #ffffff / white).
  --ink-only every remaining path is ink, including white ones.
  Everything else becomes __INK__.
Gradients count as ink. Text elements must already be outlined in the source.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

from picosvg.svg import SVG

p = argparse.ArgumentParser()
p.add_argument("source")
p.add_argument("out_dir")
p.add_argument("key")
p.add_argument("--surface", default="#ffffff,#fff,white")
p.add_argument("--drop", default="")
p.add_argument("--ink-only", action="store_true")
a = p.parse_args()


def colors(spec):
    out = set()
    for c in spec.split(","):
        c = c.strip().lower()
        if re.fullmatch(r"#[0-9a-f]{3}", c):
            c = "#" + "".join(ch * 2 for ch in c[1:])
        if c:
            out.add(c)
    return out


def norm(c):
    c = (c or "").strip().lower()
    if re.fullmatch(r"#[0-9a-f]{3}", c):
        c = "#" + "".join(ch * 2 for ch in c[1:])
    return {"white": "#ffffff", "black": "#000000"}.get(c, c)


surface, drop = colors(a.surface), colors(a.drop)
# svgo first: inlines <style> classes and style="" so picosvg can read them.
here = Path(__file__).resolve().parent
clean = Path(a.out_dir) / f".{a.key}.clean.svg"
clean.parent.mkdir(parents=True, exist_ok=True)
subprocess.run(["npx", "-y", "svgo@3.3.2", "--quiet", "--config", str(here / "svgo.config.cjs"), "-i", a.source, "-o", str(clean)], check=True)
try:
    svg = SVG.parse(str(clean)).topicosvg()
finally:
    clean.unlink(missing_ok=True)

paths, boxes = [], []
for shape in svg.shapes():
    fill = norm(getattr(shape, "fill", "") or "")
    if fill in ("none", "") or fill in drop:
        continue
    if getattr(shape, "opacity", 1) == 0 or getattr(shape, "fill_opacity", 1) == 0:
        continue
    role = "__SURFACE__" if (not a.ink_only and fill in surface) else "__INK__"
    d = shape.d
    if not d.strip():
        continue
    rule = ' fill-rule="evenodd"' if getattr(shape, "fill_rule", "nonzero") == "evenodd" else ""
    paths.append(f'<path d="{d}" fill="{role}"{rule}/>')
    boxes.append(shape.bounding_box())

if not paths:
    sys.exit("no filled paths left after color rules")

x0 = min(b.x for b in boxes); y0 = min(b.y for b in boxes)
x1 = max(b.x + b.w for b in boxes); y1 = max(b.y + b.h for b in boxes)
w, h = x1 - x0, y1 - y0
vb = f"{x0:.3f} {y0:.3f} {w:.3f} {h:.3f}"
xml = f'<svg viewBox="{vb}" fill="__INK__" xmlns="http://www.w3.org/2000/svg">' + "".join(paths) + "</svg>"
xml = re.sub(r"(\d+\.\d{3})\d+", r"\1", xml)  # trim precision

out = Path(a.out_dir); out.mkdir(parents=True, exist_ok=True)
(out / f"{a.key}.svg").write_text(xml)

preview = xml.replace("__INK__", "#000000").replace("__SURFACE__", "#dddddd")
preview = preview.replace("<svg ", f'<svg width="{max(1, round(400 * w / h)) if w / h < 4 else 1200}" height="{400 if w / h < 4 else round(1200 * h / w)}" ', 1)
tmp = out / f".{a.key}.preview.svg"
tmp.write_text(preview)
subprocess.run(["magick", "-background", "#dddddd", str(tmp), "-flatten", str(out / f"{a.key}.png")], check=False)
tmp.unlink(missing_ok=True)
print(f"{a.key}: {len(paths)} paths, aspect {w / h:.3f}, {len(xml)} bytes -> {out / (a.key + '.svg')}")
