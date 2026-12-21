# Network marks

The Networks row on title pages draws bundled one-color logos from
`Packages/NavigatorKit/Sources/NavigatorKit/Resources/NetworkMarks.json`.
Each entry has the SVG (`xml`), its `aspect` and the credited `names` that
use it. `TitleCompany.logoMark(for:)` matches names without case, accents,
spaces or punctuation. Hand-written aliases in `JellyfinService+Details.swift`
win over the names in the file.

## Sources

Use only these sources:

- Wikimedia Commons files that are public domain (usually `PD-textlogo`).
- Simple Icons (CC0 1.0).

Do not use CC BY or CC BY-SA files, English Wikipedia non-free uploads,
logo aggregator sites or press kits. Add every new mark to
`Navigator/DesignSystem/Licenses/NetworkLogos-NOTICE.txt`.

Take network names from TMDB's daily export
(`https://files.tmdb.org/p/exports/tv_network_ids_MM_DD_YYYY.json.gz`), because
the app's credits use TMDB names.

## Steps

1. Download the source SVG. Wikimedia blocks anonymous automated clients,
   so `download_pending.py` sends an identifying User-Agent and waits
   between requests. Do not run downloads in parallel.
2. Convert it to the house format and check the PNG preview:

   ```sh
   uvx --with picosvg python -I normalize_mark.py SOURCE.svg OUT_DIR KEY [--surface '#fff'] [--drop '#hex'] [--ink-only]
   ```

   The output has only paths, filled with `__INK__` (the theme color) or
   `__SURFACE__` (a knockout in the tile color), with the view box trimmed
   to the drawing.
3. Merge region folders (each with `manifest.json` and `out/KEY.svg`) into
   the JSON with `merge_marks.py`. It compresses each SVG with SVGO and
   drops names that another mark already uses.
4. Run `swift test` in `Packages/NavigatorKit`. The tests check that every
   mark parses, measures, and is found by each of its names.

Keep each mark under about 12 KB. The tile sizes each mark from its measured
ink coverage (`MeasuredNetworkMark`), so marks need no manual size tuning.
