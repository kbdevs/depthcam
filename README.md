# Depth Lens

Depth Lens makes an iPhone photo look as if it was taken through a specific real lens. It estimates depth with Apple Depth Pro 2 S, then ray-traces the lens's actual optical design to blur, fringe, vignette and distort the photo the way that lens does.

## Use it

Open a photo, take one, or try the example. The photo sits right under the top bar, as large as the layout allows, and the controls sit below it, never on it. There are two editor layouts to choose from under **Layout** in the ⋯ menu (`EditorStyle` in `App/EditorParts.swift`):

- **Aperture ring** (the default): a lens's aperture ring seen from above. It runs off both sides and fades away, with grip ridges and the stops' numbers turning under a fixed yellow index, and the look's name and f-number inside the curve. Drag it sideways to turn it; flick it and it spins on, slowing to a stop. Above it, a row of pictures (each look's sample, or your photo through each film) turns like a dial and settles with one centred under the index. A segmented switch turns the same ring into the lens's own control (such as Glow) or the film's strength.
- **Rangefinder**: three values in a row, like a rangefinder's top plate (lens, aperture, film). Lens and film carry small previews. Tap one and its control appears underneath: the row of pictures, the aperture ruler, or films with their strength.

The ring, rulers and rows click through Core Haptics (`DetentHaptics`): a crisp light click per step, a firmer one on full stops, and a dull knock when you push past either end. Turning the aperture shouldn't make you wait. After each render, while you pause, the app renders the neighbouring stops in the background, nearest first and leaning the way you last turned, and keeps up to 10. Turning to one of those shows it at once, even mid-spin. Changing anything but the aperture (photo, focus, lens, film, zoom) starts the set afresh.

**iPhone Duo**, open flat, gets the Mac app's layout instead (see [Run on Mac](#run-on-mac)): the settings in a column on the left, with pictures and sliders, Grain and glow, My films, Export (to Files) and Save to Photos, and the photo on the right under a toolbar for lens zoom, the depth map, opening, sharing and help. The photo keeps its touch gestures. Partly folded like a book, the column runs up to the fold and the photo starts after it, so nothing sits on the crease (the fold is the screen's `.division` reserved region, from iOS 27.1). Closed, turned upright or in Split View, it's the iPhone layout again, with the same photo and settings. The rule is a regular-width window that's wider than it is tall (`usesMacLayout` in `App/DepthLensView.swift`). The column, catalogues and editor state are the Mac app's own files (`Mac/MacSettingsColumn.swift`, `Mac/MacSheets.swift` and `Mac/MacEditorState.swift`), which the iPhone app builds too.

The app focuses on the main subject by itself (Vision's subject detection, then saliency, then the nearest part of the depth map); tap anything else to make it the sharp spot, or drag to move the focus. Touch and hold anywhere on the photo to see the original until you let go.

**Pinch to zoom and crop.** Two fingers zoom in, up to 8× or until about 700 of the photo's pixels span the picture, and moving them chooses what's in frame. What's on screen is what's saved. The renderer draws only the zoomed window, at full output resolution, as a window onto the whole frame (`LensRenderRequest.view`). Field position, vignetting, film grain and blur are laid out exactly as in the uncropped picture, so a zoom is a sharper crop, not a different render. While a new zoom renders, the previous picture is scaled to match, with the plain photo showing at the edges. The yellow zoom chip shows the zoom; tap it to see the whole photo again.

**Take a photo** opens Depth Lens's own camera. It shoots Apple ProRAW together with the iPhone's processed HEIC (a yellow RAW badge shows when it does), with buttons for each of the phone's cameras (0.5×, 1×, telephoto) and tap to focus. Camera switching follows only the zoom buttons, so the raw file always has the framing the viewfinder showed. Photos picked from the library use their RAW file when they have one (ProRAW, or RAW+JPEG).

**Share to Depth Lens** from Photos, Files or any app that shares a photo: Depth Lens is in the share sheet, and the photo opens in the app. The share extension (`ShareExtension/`) copies the original file (RAW, or HEIC with its HDR gain map, when the sharing app offers it) into an app group the app and extension share (`Shared/SharedPhotoInbox.swift`), then opens the app with `depthlens://shared`. Share extensions have no public API for opening their app, so the extension calls its own `UIApplication`, found through the responder chain. If that fails, the extension says the photo is ready, and the photo opens when you next open Depth Lens, if that's within 15 minutes.

Pick a **look**: Portrait, Natural, Dreamy, Swirl, Night lights, Silky, Soft glow, Movie, Vintage or Melt. Each look is one real lens from the catalogue (see `App/LensLooks.swift`), shown with a sample rendered through it. **All lenses** opens the full catalogue of 50, grouped by type and searchable, each with the same sample rendered through that lens. **Touch and hold** a look, a lens in the catalogue or a film to make it a favourite. It gets a yellow star and moves to the front of its row (newest first), and both catalogues list favourites first. Hold it again to take it off. **Blur** uses the lens's own third stops, from wide open (most blur) to f/16, on the ring or ruler, with a haptic click at each stop. Lenses with a soft-focus or defocus control get a second ruler (on the ring layout, a third setting on its switch). When everything in a photo is far away (less than 0.12 dioptres of depth), a tip explains that there is little to blur.

Pick a **film** under Film in any layout. **iPhone** keeps the photo as the iPhone processed it. Every other preset starts from the photo with the iPhone's processing taken off (see [Film presets](#film-presets)), then adds a film's colour and the effects that go with it: grain, red halation around lights, soft bloom and darker corners. **Natural** is that unprocessed photo with nothing added. The cards show your own photo through each preset; **All film** opens all 70, grouped as colour, slide, black and white, instant, cinema and creative, with credits and licences at the bottom. **Strength** blends from Natural (0 %) to the full preset in steps of 5 %. The lens blur and the film work together: the lens renders the light, then the film develops it.

The editor is styled like a camera, in portrait: a yellow focus box that clicks when you tap, a light tap when the depth map is ready, a shutter click and blink when you save, and a success or error tap when saving finishes. After saving, the button reads Saved. Tapping it opens the Photos library, where the new photo is the latest. It asks for the photo itself, through the Photos app's own undocumented `photos-navigation://contentmode?id=photos&assetuuid=…&oneUp=1` link, but Photos in iOS 27.2 (tested in the simulator) stops at the library. The `photos://` link that Photos itself uses for one photo is private to Apple's apps, and `photos-navigation://asset?uuid=…` crashes Photos. There are no captions under the looks: each look's description is in its accessibility hint and in the catalogues.

The menu holds **Zoom like the real lens**, which crops the photo to the lens's field of view, so an 85 mm lens shows what an 85 mm lens would; with it on you can drag the lens's view around the photo. Off, the default, keeps the photo's framing and the lens behaves as if it covered a larger format. The menu also shows the depth map and a short How it works page.

Subjects closer than a lens's own minimum focus distance still come into focus, as with an extension tube, down to 2.5 focal lengths.

Every stop on every lens renders. Stopped down, the focus solver and the search for each field's light beam sample a grid sized to the iris as it is, not to the open pupil. A grid sized to the open pupil used to miss a small stop, such as f/11 on an f/0.95 lens, so the lens rendered black. Vignetting is bounded too: a failed search falls back to the cos⁴ law, a stopped-down lens never vignettes more than it does wide open, and no zone drops below about three stops. A scan that renders the look-sample scene through all 50 lenses at every dial stop found 125 black renders before the fix and none after, and the darkest is the Nokton 35 f/1.2 wide open at 77 % of the scene's brightness, as that lens's heavy wide-open falloff should be.

"About this lens" in the ⋯ menu opens the lens profile: the cross-section traced from the patent, a bokeh chart across the frame and through depth, corner falloff and distortion, and the patent source.

`Scripts/LookThumbs.swift` renders the look samples and the welcome screen's before/after image from a synthetic scene; run it with a fourth argument `lenses` for the 50 lens previews. Copy the results into `App/Looks/`.

```bash
mkdir -p .work/looks && xcrun -sdk macosx metal -O3 -o .work/lens.metallib App/LensKernel.metal && swiftc -O -parse-as-library -o .work/look-thumbs App/LensCatalog.swift App/OpticalSystem.swift App/PSFBaker.swift App/LensRenderer.swift App/ImageDecoder.swift App/DepthEstimator.swift App/FilmPresets.swift Scripts/LookThumbs.swift && .work/look-thumbs App/LensCatalog.json .work/lens.metallib .work/looks && .work/look-thumbs App/LensCatalog.json .work/lens.metallib .work/looks lenses
```

## Film presets

A preset is a film colour table plus effects. To give it something to work on, the app first **develops** the photo into linear light without the iPhone's processing, as far as the file allows:

- **RAW and ProRAW** are developed neutrally with Core Image's `CIRAWFilter`: no tone curve (boost 0), no local tone mapping, no sharpening, gamut mapping off and extended range kept, so highlights stay above white. This removes the iPhone's processing completely, apart from the multi-frame noise reduction that is part of ProRAW itself.
- **HEIC and JPEG** are expanded with the photo's HDR gain map where it has one (`expandToHDR`), which gives back the highlight range the iPhone compressed. The local tone mapping, sharpening and noise reduction are baked into these pixels, so a gentler develop curve softens them but cannot remove them. Photos without a gain map get the renderer's usual guess at clipped highlights.

The developed photo's exposure is matched to the iPhone's version by median brightness, so a preset changes the photo's character rather than its exposure. The lens renders this linear light as usual (bokeh from real HDR highlights is brighter than from the iPhone's clipped ones). Then, on the GPU in the final composite (`filmFinish` in `App/LensKernel.metal`): bloom and halation from a quarter-resolution bright pass of the blurred picture, the vignette, the film's grain, a develop curve (a contrast slope around middle grey and a soft highlight shoulder; steeper for raw light), and the preset's 33³ colour table. The preset cards are rendered on the CPU from a small copy of the developed photo, through the same curve and table, without grain.

**Grain** is simulated as dye clouds, on the light before it is developed, the way colour film makes it. Each colour layer has its own grain (cyan dye in the red-sensitive layer, magenta in the green, yellow in the blue), set by how much light that layer got, so grain changes with colour as well as brightness. A crystal develops once it has caught enough light, and the largest crystals need the least, so dim light develops a few large clouds and brighter light adds more, smaller ones that overlap into a finer texture. The clouds change the negative's density, so the develop curve shapes them: deep shadows stay almost clean, the midtones show the most, and the highlights roll off. Each dye also absorbs a little of the other colours, which ties the channels together. Black-and-white films have one layer of silver grains and no colour grain.

The clouds come from a grain plate built once on the GPU (`grainPlate`, about 9 MB): a 768 × 768 tile of dye at twelve levels of development, with mipmaps, so a small preview averages the clouds under each pixel the way a scan does. Each layer reads it twice, turned and scaled differently, so the pattern never visibly repeats. Clump size is fixed relative to the picture, so the preview matches the full-size export scaled down, and a zoomed view shows the same grain magnified.

The colour tables come from openly licensed film simulations, and `Presets/CREDITS.md` lists each one's source:

- 61 from the RawTherapee Film Simulation Collection by Pat David, Pavlov Dmitry and Michael Ezra (CC BY-SA 4.0).
- 4 from spektrafilm by Andrea Volpato (CC BY-SA 4.0), adapted to sRGB input by sjclijie.
- 2 from Spectral Film LUT by Jan Lohse (MIT).

Licence texts are in `Presets/LICENSES/`. The tables keep their licences; the app code and photos made with it are not covered by them. The names, descriptions and effect settings are Depth Lens's own, and `Scripts/preset_extras.json` adds three presets that reuse a table with stronger effects (Night Movie, Soft Mist, Golden Glow). Film names describe the stock each preset imitates; Depth Lens isn't affiliated with any film maker.

To rebuild `Presets/` from a folder of curated `.cube` files and their `manifest.json` (fields as in `Presets/presets.json`, plus `input`, `license` and `attribution`):

```bash
python3 -I Scripts/build_presets.py path/to/manifest.json Presets --extras Scripts/preset_extras.json --featured portra-400,gold-200,ektar-100,pro-400h,kodachrome-64,velvia-50,night-movie,soft-mist,vision3-250d,polaroid-669,tri-x-400,lomo-x-pro
```

`Scripts/AppIcon.swift` draws the app icon: a flower in sharp focus inside the editor's yellow focus box, with night lights melting into bokeh behind it. It writes the icon, its dark-mode copy and a grayscale version for tinted home screens into the asset catalog, plus a preview at home-screen sizes in `.work/app-icon-preview.png`:

```bash
swiftc -O -parse-as-library -o .work/app-icon Scripts/AppIcon.swift && .work/app-icon App/Assets.xcassets/AppIcon.appiconset
```

## Check every screen

`UITests/DepthLensQATests.swift` walks the app through every state (welcome, finding depth, editor, focus, blur dial, looks, all lenses, lens profile, menu, depth map, zoom, help, save) and attaches a screenshot of each:

```bash
xcodebuild test -project DepthLens.xcodeproj -scheme DepthLens -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -resultBundlePath .work/qa/QA.xcresult -only-testing:DepthLensUITests && xcrun xcresulttool export attachments --path .work/qa/QA.xcresult --output-path .work/qa/shots
```

## How the emulation works

Each lens is a prescription from the patent example that the production lens follows: every surface's radius, spacing, glass index and Abbe number, plus aspheric coefficients and focusing spacings where the patent gives them. The prescriptions live in `Lenses/` and are documented in [Lenses/README.md](Lenses/README.md).

For each render, the app:

1. Focuses the lens on the tapped point. Unit-focusing lenses move as a block; internal-focus lenses keep the sensor fixed and move their focusing group to the tabulated spacings.
2. Traces about 7 million rays on the GPU at eight wavelengths, through every surface, the iris blades and the element rims, for seven positions from the centre to the corner and fifteen depths through the scene. That gives a table of point-spread functions. Spherical aberration (bright or soft bokeh rims, wide-open glow), coma, astigmatism, field curvature, swirl, cat's-eye vignetting and longitudinal colour all come from the trace.
3. Traces chief rays for the lens's distortion, lateral colour and relative illumination.
4. Renders the blur by gathering each neighbour's traced PSF, rotated to its position in the frame, with occlusion rules for foreground and background. Each pixel samples its own blur disc densely and the wider reach of nearby blur separately, so lightly blurred pixels next to heavily blurred ones stay consistent. Light spilled by blurred things in front is kept as its own layer and smoothed, which removes the dotted noise that used to appear along depth edges, and near the soft edge of a blurred object the sharper background shows through, as it does through a real lens. Bright isolated highlights are lifted out and stamped as exact PSF sprites, so bokeh balls show the lens's real shape.
5. Composites at full resolution: the sharp photo where it is in focus, the traced blur elsewhere, the lens's in-focus glow, its distortion and lateral colour, and its vignetting. Where sharp meets blurred, each output pixel picks its side by matching its colour against the working pixels on either side (joint bilateral upsampling), so the boundary follows the photo's own edges pixel for pixel; sharp areas under a blurred foreground keep the photo's full resolution.

Where a patent omits details, the app follows standard practice and the profile notes say so. Most old patents do not mark the stop position, so it sits mid-gap. Where element diameters are not published, each element passes the full axial beam and part of the corner beam, limited to 87 % of its radius; f/1.4 lenses then lose about two stops in the corners, as real ones do.

## Add a lens

Transcribe the patent example into `Lenses/<id>.json`, then validate it and rebuild the catalogue. The validator checks the paraxial focal length, back focus and overall length against the patent, plus the glass values and a real marginal ray.

```bash
python3 -I Scripts/lens_validate.py Lenses/*.json && python3 -I Scripts/build_catalog.py
```

`Scripts/pdf_pages.swift` renders patent PDF pages to images for reading old scanned tables.

## Run on iPhone

`project.yml` signs with the free Personal Team `KFSA489TKA`. To use another team, change `DEVELOPMENT_TEAM` and `DEPTHLENS_APP_ID` (the app's bundle ID, which must be unique; the share extension and the app group are named after it), then run `xcodegen generate`. Build the model first (see below). With the iPhone plugged in and unlocked, build and install from the workspace:

```bash
xcodebuild -project DepthLens.xcodeproj -scheme DepthLens -configuration Release -destination 'id=<iPhone UDID>' -derivedDataPath .work/DeviceBuild -allowProvisioningUpdates -allowProvisioningDeviceRegistration build -quiet && xcrun devicectl device install app --device '<iPhone UDID>' .work/DeviceBuild/Build/Products/Release-iphoneos/DepthLens.app
```

`xcrun devicectl list devices` shows the UDID. Apps signed by a free team stop opening after 7 days; run the command again to renew the signature. You can also open `DepthLens.xcodeproj` in Xcode, select your iPhone and run. The project targets iOS 18 or later. Run `xcodegen generate` after adding source files or changing `project.yml`.

The converted model is not in the repository, because its 105 MB weights file is over GitHub's file size limit. Build it on an Apple silicon Mac before the first app build: install `uv` and run:

```bash
./Scripts/prepare-model.sh
```

## Run on Mac

The `DepthLensMac` scheme builds the Mac app from the same engine, for Apple silicon Macs on macOS 15 or later. It has two columns: settings on the left with sliders instead of the ring, and the photo on the right. Under Film there are grain, halation, bloom and vignette sliders, and **Save as My Film…** keeps the result. iPhone Duo uses the same layout when it's open. It's ad-hoc signed, so it runs on the Mac that built it. Build the model first, then:

```bash
xcodebuild -project DepthLens.xcodeproj -scheme DepthLensMac -configuration Release -derivedDataPath .work/MacBuild build -quiet && open ".work/MacBuild/Build/Products/Release/Depth Lens.app"
```

## TestFlight

`.github/workflows/testflight.yml` keeps the TestFlight beta from expiring (builds expire 90 days after upload). On the 1st of every month, GitHub's Xcode 27 runner builds the model and both apps. It then uploads the iPhone and Mac builds and submits them for beta review. The release team's ID, certificates, profiles and App Store Connect API key are repository secrets, listed at the top of the workflow. To run it by hand, use the Actions tab.

## Model

The bundled Core ML package is 101 MiB with FP32 weights, shared by four input sizes. The app runs one depth prediction per photo at 1536 × 1152 or 1152 × 1536, about the resolution it renders the blur at, and reuses it for every lens, aperture and focus change; Depth Pro 2 resolves finer edges at larger input sizes. If that size fails, it falls back to 512 × 384. On an M-series Mac the large size takes about 150 ms (512 × 384 takes 8 ms). [Depth Pro 2](https://github.com/apple-aiml-research/ml-depth-pro-2)

Apple limits the model and its derivatives to non-commercial scientific research and academic development. [Model license](Model/LICENSE_MODEL.txt)
