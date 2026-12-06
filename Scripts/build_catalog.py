#!/usr/bin/env python3
"""Validate Lenses/*.json and write the app's lens catalogue (App/LensCatalog.json).

Usage: python3 -I Scripts/build_catalog.py
Only prescriptions that pass Scripts/lens_validate.py are included.
"""
import contextlib
import glob
import io
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "Scripts"))
import lens_validate  # noqa: E402

CATEGORIES = {"normal", "wide", "portrait", "tele", "vintage", "soft", "cine", "medium-format", "special"}
FORMATS = {"35mm", "apsc", "44x33", "645", "6x6", "6x7", "s35"}


def number(value, kind=float):
    if value is None or isinstance(value, bool):
        return None
    try:
        return kind(value)
    except (TypeError, ValueError):
        return None


def text(value):
    return value.strip() if isinstance(value, str) and value.strip() else None


def normalise(lens):
    design = lens["design"]
    surfaces = []
    for s in design["surfaces"]:
        out = {"r": float(s.get("r") or 0), "d": float(s.get("d") or 0)}
        if s.get("nd") is not None:
            out["nd"] = float(s["nd"])
            out["vd"] = float(s.get("vd") or 50)
        if s.get("stop"):
            out["stop"] = True
        if number(s.get("sd")):
            out["sd"] = float(s["sd"])
        if number(s.get("k")):
            out["k"] = float(s["k"])
        if number(s.get("absorb")):
            out["absorb"] = float(s["absorb"])
        coefficients = {str(int(p)): float(v) for p, v in (s.get("a") or {}).items() if number(v)}
        if coefficients:
            out["a"] = coefficients
        surfaces.append(out)
    source = lens.get("source") or {}
    result = {
        "id": lens["id"],
        "maker": lens["maker"],
        "name": lens["name"],
        "year": number(lens.get("year"), int),
        "category": lens.get("category") if lens.get("category") in CATEGORIES else "special",
        "format": lens.get("format") if lens.get("format") in FORMATS else "35mm",
        "focalLength": float(lens["focalLength"]),
        "maxAperture": float(lens["maxAperture"]),
        "minAperture": number(lens.get("minAperture")),
        "blades": number(lens.get("blades"), int),
        "bladeCurvature": number(lens.get("bladeCurvature")),
        "closeFocus": number(lens.get("closeFocus")),
        "focusing": text(lens.get("focusing")),
        "elements": text(lens.get("elements")),
        "look": text(lens.get("look")),
        "source": {key: text(source.get(key)) for key in ("patent", "example", "url", "inventors", "notes")},
        "design": {
            "focalLength": float(design["focalLength"]),
            "fNumber": number(design.get("fNumber")),
            "halfField": number(design.get("halfField")),
            "surfaces": surfaces,
        },
    }
    gaps = []
    for gap in lens.get("focusGaps") or []:
        surface, infinity, close, distance = (number(gap.get("surface"), int), number(gap.get("infinity")),
                                              number(gap.get("close")), number(gap.get("closeDistance")))
        if None not in (surface, infinity, close, distance):
            gaps.append({"surface": surface, "infinity": infinity, "close": close, "closeDistance": distance})
    if gaps:
        result["focusGaps"] = gaps
    control = lens.get("control")
    if isinstance(control, dict) and control.get("positive"):
        def offsets(items):
            out = []
            for item in items or []:
                surface, delta = number(item.get("surface"), int), number(item.get("delta"))
                if surface and delta is not None and 1 <= surface <= len(surfaces):
                    out.append({"surface": surface, "delta": delta})
            return out
        result["control"] = {
            "name": text(control.get("name")) or "Control",
            "lowLabel": text(control.get("lowLabel")) or "Off",
            "highLabel": text(control.get("highLabel")) or "On",
            "positive": offsets(control.get("positive")),
            "negative": offsets(control.get("negative")),
        }
    character = lens.get("character") or {}
    traits = {key: number(character.get(key)) for key in ("apodization", "glare", "anamorphic")}
    if any(v is not None for v in traits.values()):
        result["character"] = traits
    return result


def main():
    catalogue, skipped = [], []
    for path in sorted(glob.glob(os.path.join(ROOT, "Lenses", "*.json"))):
        with contextlib.redirect_stdout(io.StringIO()) as report:
            ok = lens_validate.check(path)
        if not ok:
            skipped.append((os.path.basename(path), report.getvalue().strip().splitlines()[-1]))
            continue
        with open(path) as handle:
            catalogue.append(normalise(json.load(handle)))
    out = os.path.join(ROOT, "App", "LensCatalog.json")
    with open(out, "w") as handle:
        json.dump(catalogue, handle, separators=(",", ":"))
    print(f"wrote {len(catalogue)} lenses to {os.path.relpath(out, ROOT)}")
    for name, reason in skipped:
        print(f"skipped {name}: {reason}")


if __name__ == "__main__":
    main()
