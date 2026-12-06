# Lens prescriptions

Each JSON file describes one real lens. The optical data comes from the patent example that the production lens follows, transcribed number for number. The app ray-traces these surfaces to get each lens's bokeh, aberrations, vignetting and distortion.

Validate every file before it ships:

```bash
python3 -I Scripts/lens_validate.py Lenses/*.json
```

## Fields

| Field | Meaning |
|---|---|
| `id` | kebab-case, `maker-name-focal-fnumber`, e.g. `helios-44-2-58-f2` |
| `maker`, `name` | Display names, e.g. `Leica`, `Summilux-M 50mm f/1.4 II` |
| `year` | Year the lens went on sale |
| `category` | `normal`, `wide`, `portrait`, `tele`, `vintage`, `soft`, `cine`, `medium-format`, `special` |
| `format` | `35mm`, `apsc`, `44x33`, `645`, `6x6`, `6x7`, `s35` |
| `focalLength`, `maxAperture`, `minAperture` | Production values (mm, f-numbers) |
| `blades` | Aperture blade count; `null` if unknown |
| `bladeCurvature` | 0 = straight blades, 1 = circular at every stop. Use 0.6 when the maker advertises rounded blades, 0.15 otherwise |
| `closeFocus` | Minimum focus distance in metres |
| `focusing` | `unit`, `front`, `internal`, `rear` or `floating` |
| `elements` | `elements/groups`, e.g. `7/6` |
| `look` | One factual line, at most 80 characters, about how the lens renders |
| `source` | `patent`, `example`, `url`, `inventors`, `lensIndex`, `specs`, `notes` |
| `design.units` | `normalized` (f = 1 or 100) or `mm` |
| `design.focalLength` | Focal length stated in the source, in source units |
| `design.fNumber`, `design.halfField` | Stated f-number and half field angle in degrees |
| `design.bfl`, `design.oal` | Stated back focus and vertex-to-vertex length, or `null` |
| `design.focalLengthTolerance` | Only when the source states a rounded focal length: the relative tolerance (at most 0.02), explained in `source.notes` |
| `design.surfaces` | One object per surface, front to back |

Each surface has:

- `r`: radius of curvature in source units, `0` for flat
- `d`: distance to the next surface; the last surface carries the back focus
- `nd`, `vd`: index and Abbe number of the glass after the surface; omit both for air
- `stop`: `true` on the aperture stop, which is a flat surface (`r: 0`) inserted into the air gap that holds the iris
- `sd`: semi-diameter (half the effective diameter), only when the source gives it
- `absorb`: absorption coefficient (per source length unit) of the glass after the surface, for neutral-density apodization elements such as the Minolta STF's
- `k`, `a`: conic constant and aspheric coefficients for `z = c h² / (1 + √(1 − (1 + k) c² h²)) + Σ A_n hⁿ`, with `a` keyed by power, e.g. `{"4": -1.2e-6, "6": 3.4e-9}`. A sphere has `k = 0`
- `focusGaps` (optional, on the lens): `[{"surface": 12, "infinity": 3.2, "close": 9.8, "closeDistance": 0.45}]` for gaps that change while focusing. `surface` is the 1-based position in this file's `surfaces` array whose `d` changes, so `infinity` must equal that entry's `d`. `closeDistance` is the object distance in metres for the `close` values
- `control` (optional, on the lens): a mechanical control that moves lens groups, such as soft focus or defocus control. `{"name": "Soft focus", "lowLabel": "Sharp", "highLabel": "Soft", "positive": [{"surface": 6, "delta": 9.2}], "negative": [...]}` adds each `delta` (source units) to that surface's `d` at full setting. `negative` is for two-way controls. Copy the spacings from the patent's tabulated positions
