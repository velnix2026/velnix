#!/usr/bin/env python3
"""Repair the bundled Cairo print font for Arabic presentation forms.

Why this exists
---------------
The Flutter ``pdf`` package does not run OpenType GSUB shaping. Instead it
shapes Arabic by rewriting every letter to its Unicode *presentation form*
(U+FB50..U+FEFF) and then looks the glyph up in the embedded font's ``cmap``.

Our bundled ``Cairo-Regular.ttf`` / ``Cairo-Bold.ttf`` (Google Fonts) rely on
GSUB and therefore contain **no isolated presentation forms** (U+FE8D, U+FEA9,
U+FEED, U+FEF1, ...). The ``pdf`` package masks this with a small
``basicToIsolatedMappings`` table in ``pdf/src/pdf/font/bidi_utils.dart`` that
aliases each isolated form to the base-letter glyph — but that table has a typo:
it maps ``U+064A`` (yeh) to ``U+FEEF`` (which is actually ALEF MAKSURA) instead
of ``U+FEF1``. As a result an isolated yeh — exactly the last letter of «وادي»,
«أي», «بي» … — is never matched, ``glyphMetrics`` returns zero and the letter
silently vanishes from the printed voucher.

Fix: add the missing isolated presentation forms to the font ``cmap``, each
pointing at the glyph of its base letter (already present). The font then
covers everything the shaper can emit, independently of the package's alias
table. This is a pure coverage addition: no outline, metric, name or glyph
order is touched. Run it only when the Cairo assets are replaced upstream.

Usage::

    python3 scripts/repair_cairo_arabic_cmap.py --check   # verify only
    python3 scripts/repair_cairo_arabic_cmap.py --write   # repair in place
"""

from __future__ import annotations

import argparse
import sys
import unicodedata
from pathlib import Path

from fontTools.ttLib import TTFont

FONTS = [
    Path("assets/fonts/Cairo-Regular.ttf"),
    Path("assets/fonts/Cairo-Bold.ttf"),
]

# U+FE80..U+FEF4 covers the isolated forms of the basic Arabic letters.
ISOLATED_RANGE = range(0xFE80, 0xFEF5)

# ``head`` carries a checksum/timestamp and legitimately changes on rewrite.
IGNORED_TABLES = {"head", "GlyphOrder"}


def _isolated_base(codepoint: int) -> int | None:
    """Base letter of an ``<isolated>`` presentation form, or None."""
    name = unicodedata.name(chr(codepoint), "")
    if "ISOLATED FORM" not in name:
        return None
    decomposition = unicodedata.decomposition(chr(codepoint))
    parts = decomposition.split()
    if len(parts) == 2 and parts[0] == "<isolated>":
        return int(parts[1], 16)
    return None


def _missing_isolated(cmap: dict[int, str]) -> dict[int, str]:
    """Isolated forms absent from the cmap, mapped to their base glyph name."""
    out: dict[int, str] = {}
    for codepoint in ISOLATED_RANGE:
        if codepoint in cmap:
            continue
        base = _isolated_base(codepoint)
        if base is None:
            continue
        glyph = cmap.get(base)
        if glyph is not None:
            out[codepoint] = glyph
    return out


def _table_bytes(font: TTFont) -> dict[str, bytes]:
    return {
        tag: font.reader[tag]
        for tag in font.keys()
        if tag not in IGNORED_TABLES
    }


def process(path: Path, write: bool) -> bool:
    if not path.exists():
        print(f"missing font: {path}", file=sys.stderr)
        return False

    font = TTFont(path)
    before = _table_bytes(font)
    glyph_order_before = font.getGlyphOrder()

    cmap = font.getBestCmap()
    missing = _missing_isolated(cmap)
    if not missing:
        print(f"{path}: already covers {len(list(ISOLATED_RANGE))} isolated forms")
        return True

    print(f"{path}: adding {len(missing)} isolated form(s)")
    for table in font["cmap"].tables:
        if table.format not in (4, 6, 12) or not table.isUnicode():
            continue
        for codepoint, glyph in missing.items():
            table.cmap.setdefault(codepoint, glyph)

    output = path if write else path.with_suffix(path.suffix + ".repaired")
    font.save(str(output))

    # Verify the repair changed nothing but the cmap.
    reparsed = TTFont(output)
    after = _table_bytes(reparsed)
    changed = sorted(
        tag for tag in set(before) | set(after)
        if before.get(tag) != after.get(tag)
    )
    if changed != ["cmap"]:
        print(f"{path}: unexpected table changes: {changed}", file=sys.stderr)
        return False
    if reparsed.getGlyphOrder() != glyph_order_before:
        print(f"{path}: glyph order changed", file=sys.stderr)
        return False
    still_missing = _missing_isolated(reparsed.getBestCmap())
    if still_missing:
        print(f"{path}: still missing {len(still_missing)}", file=sys.stderr)
        return False

    print(f"{path}: OK (only cmap changed) -> {output}")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--check", action="store_true", help="verify coverage")
    group.add_argument("--write", action="store_true", help="repair in place")
    args = parser.parse_args()

    ok = True
    for path in FONTS:
        if args.check:
            font = TTFont(path)
            missing = _missing_isolated(font.getBestCmap())
            if missing:
                ok = False
                names = ", ".join(f"U+{cp:04X}" for cp in sorted(missing))
                print(f"{path}: MISSING {names}", file=sys.stderr)
            else:
                print(f"{path}: complete")
        else:
            ok = process(path, write=True) and ok
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
