"""Builds the app's film presets from curated .cube colour tables.

Reads a manifest (see .work/luts/out/manifest.json) and the .cube files beside it, and writes
Presets/presets.json plus one PNG strip per colour table: 33 blue slices side by side, red across
and green down, 8 bits per channel. Only tables made for normal display pictures (input "rec709")
are used, since the app feeds presets its own developed, display-ready photo.

Extras (Scripts/preset_extras.json) are Depth Lens's own presets that reuse another preset's colour
table with different effects. The manifest's LICENSES folder and ATTRIBUTION.md are copied beside
the presets, since the colour tables' licences travel with them.

Usage: python3 -I Scripts/build_presets.py <manifest.json> <out-dir> [--featured a,b,c] [--extras extras.json]
"""

import json
import os
import shutil
import struct
import sys
import zlib

SIZE = 33
CATEGORIES = {"colorFilm", "slideFilm", "blackAndWhite", "instant", "cinema", "creative"}
EFFECT_KEYS = {"grain": 0.0, "grainSize": 1.0, "halation": 0.0, "bloom": 0.0, "vignette": 0.0}


def read_cube(path):
    size = None
    lo, hi = [0.0] * 3, [1.0] * 3
    values = []
    with open(path, "r", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            head = line.split()[0].upper()
            if head == "LUT_3D_SIZE":
                size = int(line.split()[1])
            elif head == "DOMAIN_MIN":
                lo = [float(v) for v in line.split()[1:4]]
            elif head == "DOMAIN_MAX":
                hi = [float(v) for v in line.split()[1:4]]
            elif head in ("TITLE", "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE", "LUT_3D_INPUT_RANGE"):
                if head.startswith("LUT_1D"):
                    raise ValueError("1D tables are not supported")
                continue
            else:
                parts = line.split()
                if len(parts) == 3:
                    values.append(tuple(float(v) for v in parts))
    if size is None or len(values) != size ** 3:
        raise ValueError(f"expected {size}^3 entries, found {len(values)}")
    if lo != [0.0] * 3 or hi != [1.0] * 3:
        raise ValueError("only 0...1 domains are supported")
    return size, values


def sample(size, values, r, g, b):
    """Trilinear lookup, red fastest."""
    n = size - 1
    def split(v):
        p = min(max(v, 0.0), 1.0) * n
        i = min(int(p), n - 1)
        return i, p - i
    (ri, rf), (gi, gf), (bi, bf) = split(r), split(g), split(b)
    def at(x, y, z):
        return values[(z * size + y) * size + x]
    out = []
    for c in range(3):
        c000, c100 = at(ri, gi, bi)[c], at(ri + 1, gi, bi)[c]
        c010, c110 = at(ri, gi + 1, bi)[c], at(ri + 1, gi + 1, bi)[c]
        c001, c101 = at(ri, gi, bi + 1)[c], at(ri + 1, gi, bi + 1)[c]
        c011, c111 = at(ri, gi + 1, bi + 1)[c], at(ri + 1, gi + 1, bi + 1)[c]
        x00, x10 = c000 + (c100 - c000) * rf, c010 + (c110 - c010) * rf
        x01, x11 = c001 + (c101 - c001) * rf, c011 + (c111 - c011) * rf
        y0, y1 = x00 + (x10 - x00) * gf, x01 + (x11 - x01) * gf
        out.append(y0 + (y1 - y0) * bf)
    return out


def png_chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def write_strip(path, size, values):
    width = size * size
    rows = []
    for g in range(size):
        row = bytearray()
        for b in range(size):
            for r in range(size):
                if size == SIZE and len(values) == SIZE ** 3:
                    rgb = values[(b * size + g) * size + r]
                else:
                    rgb = sample(size, values, r / (SIZE - 1), g / (SIZE - 1), b / (SIZE - 1))
                row.extend(max(0, min(255, int(round(v * 255)))) for v in rgb)
        # PNG "Sub" filter: each byte minus the byte one pixel to the left.
        filtered = bytearray(row[:3]) + bytearray((row[i] - row[i - 3]) & 0xFF for i in range(3, len(row)))
        rows.append(b"\x01" + bytes(filtered))
    data = b"\x89PNG\r\n\x1a\n"
    data += png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, size, 8, 2, 0, 0, 0))
    data += png_chunk(b"sRGB", b"\x00")
    data += png_chunk(b"IDAT", zlib.compress(b"".join(rows), 9))
    data += png_chunk(b"IEND", b"")
    with open(path, "wb") as handle:
        handle.write(data)


def resample(size, values):
    if size == SIZE:
        return values
    out = []
    for b in range(SIZE):
        for g in range(SIZE):
            for r in range(SIZE):
                out.append(tuple(sample(size, values, r / (SIZE - 1), g / (SIZE - 1), b / (SIZE - 1))))
    return out


def option(name):
    if name in sys.argv:
        index = sys.argv.index(name)
        if index + 1 < len(sys.argv):
            return sys.argv[index + 1]
    return None


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        sys.exit(2)
    manifest_path, out_dir = sys.argv[1], sys.argv[2]
    featured = (option("--featured") or "").split(",")
    featured = [preset_id for preset_id in featured if preset_id]
    extras = []
    if option("--extras"):
        with open(option("--extras"), "r", encoding="utf-8") as handle:
            extras = json.load(handle)
    source_dir = os.path.dirname(os.path.abspath(manifest_path))
    with open(manifest_path, "r", encoding="utf-8") as handle:
        manifest = json.load(handle)

    luts_dir = os.path.join(out_dir, "luts")
    if os.path.isdir(luts_dir):
        shutil.rmtree(luts_dir)
    os.makedirs(luts_dir)
    presets = []
    for entry in manifest:
        preset_id = entry["id"]
        if entry.get("input", "rec709") != "rec709":
            print(f"skip {preset_id}: made for {entry.get('input')}")
            continue
        if entry.get("category") not in CATEGORIES:
            print(f"skip {preset_id}: unknown category {entry.get('category')}")
            continue
        try:
            size, values = read_cube(os.path.join(source_dir, f"{preset_id}.cube"))
        except (OSError, ValueError) as error:
            print(f"skip {preset_id}: {error}")
            continue
        values = resample(size, values)
        write_strip(os.path.join(luts_dir, f"{preset_id}.png"), SIZE, values)
        effects = dict(EFFECT_KEYS)
        for key in EFFECT_KEYS:
            value = (entry.get("effects") or {}).get(key)
            if isinstance(value, (int, float)):
                effects[key] = float(value)
        credit = entry.get("attribution") or entry.get("source")
        license_id = entry.get("license")
        if credit and license_id and license_id not in credit:
            credit = f"{credit} ({license_id})"
        presets.append({
            "id": preset_id,
            "name": entry["name"][:18],
            "category": entry["category"],
            "description": entry.get("description", ""),
            "lut": f"{preset_id}.png",
            "effects": effects,
            "credit": credit,
        })

    for extra in extras:
        base = next((preset for preset in presets if preset["id"] == extra["lutFrom"]), None)
        if base is None:
            print(f"skip extra {extra['id']}: no preset {extra['lutFrom']}")
            continue
        effects = dict(EFFECT_KEYS)
        effects.update({key: float(value) for key, value in extra.get("effects", {}).items() if key in EFFECT_KEYS})
        presets.append({
            "id": extra["id"],
            "name": extra["name"][:18],
            "category": extra["category"],
            "description": extra["description"],
            "lut": base["lut"],
            "effects": effects,
            "credit": base["credit"],
        })

    for name in ("LICENSES",):
        source = os.path.join(source_dir, name)
        if os.path.isdir(source):
            target = os.path.join(out_dir, name)
            if os.path.isdir(target):
                shutil.rmtree(target)
            shutil.copytree(source, target)
    attribution = os.path.join(source_dir, "ATTRIBUTION.md")
    if os.path.isfile(attribution):
        shutil.copyfile(attribution, os.path.join(out_dir, "CREDITS.md"))

    ids = {preset["id"] for preset in presets}
    missing = [preset_id for preset_id in featured if preset_id not in ids]
    if missing:
        print("featured but not built:", ", ".join(missing))
    catalog = {"featured": [preset_id for preset_id in featured if preset_id in ids], "presets": presets}
    with open(os.path.join(out_dir, "presets.json"), "w", encoding="utf-8") as handle:
        json.dump(catalog, handle, indent=1, ensure_ascii=False)
        handle.write("\n")
    print(f"{len(presets)} presets, {len(catalog['featured'])} featured -> {out_dir}")


if __name__ == "__main__":
    main()
