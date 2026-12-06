# Attribution for bundled film-look LUTs

67 looks, three upstream sources. Every look is converted to a 33x33x33 `.cube` (trilinear resampling), which counts as a modification under CC BY-SA 4.0. Per-look source, licence and credit text are in `manifest.json`; licence texts are in `LICENSES/`.

## 1. RawTherapee Film Simulation Collection (HaldCLUT) — 61 looks — CC BY-SA 4.0

- Authors: Pat David, Pavlov Dmitry, Michael Ezra (credits and licence line taken from the archive's own `README.txt`: "RawTherapee Film Simulation Collection version 2015-09-20 / CC BY-SA 4.0").
- Pages: https://rawpedia.pixls.us/film_simulation/ , download https://rawtherapee.com/shared/HaldCLUT.zip
- Licence: https://creativecommons.org/licenses/by-sa/4.0/ (text in `LICENSES/CC-BY-SA-4.0_legalcode.txt`; collection README in `LICENSES/RawTherapee-HaldCLUT_README.txt`).
- Credit text: **RawTherapee Film Simulation Collection by Pat David, Pavlov Dmitry and Michael Ezra, licensed CC BY-SA 4.0.**
- Changes: the level-12 HaldCLUT PNGs (144^3 entries) were resampled to 33^3 `.cube` files; names, descriptions and effect suggestions are Depth Lens's own.
- The README's trademark disclaimer applies: film and brand names identify the stock being approximated only; neither the authors nor this project are affiliated with or endorsed by the trademark owners.

## 2. spektrafilm by Andrea Volpato — 4 looks — CC BY-SA 4.0

- Upstream: https://github.com/andreavolpato/spektrafilm (profiles and LUTs under `SPEKTRAFILM_LICENSE.txt`: CC BY-SA 4.0 with a non-binding preamble; the code is GPL-3.0 but no code is used here).
- Obtained from the third-party adaptation https://github.com/sjclijie/grmod-origin-luts (GR Film LUT Pack): LUTs rebuilt with sRGB input instead of Panasonic V-Log, 65^3 grid. Only the files that repo labels CC-BY-SA-4.0 are used; its six files with no licence statement are NOT used.
- Licence: `LICENSES/spektrafilm_LICENSE.txt` (preamble + full CC BY-SA 4.0 text); intermediate repo notices in `LICENSES/grmod-origin-luts_*`.
- Credit text: **spektrafilm by Andrea Volpato, https://github.com/andreavolpato/spektrafilm, licensed CC BY-SA 4.0. Modified (sRGB input adaptation by sjclijie; resampled to 33^3 for Depth Lens).**
- The author asks, non-bindingly: keep the licence file unchanged, credit in the app's credits/about page, do not use the name "spektrafilm" in product branding, do not sell the LUTs themselves as a paid pack, do not train commercial AI models on them. Factual reference ("uses spektrafilm LUTs") is welcome.

## 3. Spectral Film LUT by Jan Lohse — 2 looks — MIT

- Upstream: https://github.com/JanLohse/spectral_film_lut — Copyright (c) 2026 Jan Lohse (`LICENSES/spectral_film_lut_MIT_LICENSE.txt`).
- Obtained via the same grmod-origin-luts adaptation (sRGB input, rebuilt from GRKit source recipes; GRKit is MIT, Copyright (c) 2026 ahonn, see `LICENSES/GRKit_*`).
- Credit text: **Spectral Film LUT by Jan Lohse (MIT). Modified (sRGB input adaptation by sjclijie; resampled to 33^3 for Depth Lens).**

## Share-alike note

The CC BY-SA 4.0 licences apply to the LUT files (and adaptations of them), not to the app code or to photos made with them. Anyone who redistributes modified LUTs must keep CC BY-SA 4.0 for those files, with credit and a modification notice.

## Per-look table

| id | name | category | licence | source |
|---|---|---|---|---|
| portra-160 | Portra 160 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| portra-400 | Portra 400 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| portra-400-nc | Portra 400 NC | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| portra-800 | Portra 800 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| portra-800-push | Portra 800 Push | colorFilm | CC-BY-SA-4.0 | spektrafilm |
| ektar-100 | Ektar 100 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| pro-400h | Pro 400H | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| superia-100 | Superia 100 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| superia-400 | Superia 400 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| superia-1600 | Superia 1600 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| superia-xtra-800 | Superia X-Tra 800 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| reala-100 | Reala 100 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| vista-200 | Vista 200 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| ultra-color-100 | Ultra Color 100 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| elite-color-200 | Elite Color 200 | colorFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| gold-200 | Gold 200 | colorFilm | CC-BY-SA-4.0 | spektrafilm |
| velvia-50 | Velvia 50 | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| velvia-100 | Velvia 100 | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| provia-100f | Provia 100F | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| provia-400x | Provia 400X | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| astia-100f | Astia 100F | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| ektachrome-100 | Ektachrome 100 | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| kodachrome-25 | Kodachrome 25 | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| kodachrome-64 | Kodachrome 64 | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| elite-chrome-200 | Elite Chrome 200 | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| elite-extra-color | Elite Extra Color | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| precisa-100 | Precisa 100 | slideFilm | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polaroid-669 | Polaroid 669 | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polaroid-669-cold | Polaroid 669 Cold | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polaroid-690 | Polaroid 690 | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polaroid-px70 | Polaroid PX-70 | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polaroid-px680 | Polaroid PX-680 | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| time-zero-expired | Time Zero Expired | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polachrome | Polachrome | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| fuji-fp-100c | Fuji FP-100C | instant | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| tri-x-400 | Tri-X 400 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| tri-x-400-push | Tri-X 400 Push | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| hp5-plus-400 | HP5 Plus 400 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| hp5-plus-soft | HP5 Plus Soft | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| delta-100 | Delta 100 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| delta-3200 | Delta 3200 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| t-max-400 | T-Max 400 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| t-max-3200 | T-Max 3200 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| acros-100 | Acros 100 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| rollei-retro-80s | Rollei Retro 80S | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| rollei-ortho-25 | Rollei Ortho 25 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| rollei-ir-400 | Rollei IR 400 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| kodak-hie | Kodak HIE | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polaroid-667 | Polaroid 667 | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| polaroid-px100-warm | PX-100 Warm Tone | blackAndWhite | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| vision3-250d | Vision3 250D | cinema | CC-BY-SA-4.0 | spektrafilm |
| vision3-500t | Vision3 500T | cinema | CC-BY-SA-4.0 | spektrafilm |
| eterna-500t | Eterna 500T | cinema | MIT | Spectral Film LUT |
| bleach-bypass | Bleach Bypass | cinema | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| teal-and-orange | Teal and Orange | cinema | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| cold-future | Cold Future | cinema | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| aerocolor-iv | Aerocolor IV | creative | MIT | Spectral Film LUT |
| cross-process | Cross Process | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| cross-process-blue | Cross Process Blue | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| lomo-x-pro | Lomo X-Pro | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| redscale | Redscale | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| soft-fade | Soft Fade | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| fall-colors | Fall Colors | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| crisp-warm | Crisp Warm | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| crisp-winter | Crisp Winter | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| drop-blues | Drop Blues | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
| teal-magenta-gold | Teal Magenta Gold | creative | CC-BY-SA-4.0 | RawTherapee HaldCLUT |
