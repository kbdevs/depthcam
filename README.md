# Depth Lens

Depth Lens makes an iPhone photo look as if it was taken through a specific real lens. It estimates depth with Apple Depth Pro 2 S, then ray-traces the lens's actual optical design to blur, fringe, vignette and distort the photo the way that lens does.

## Use it

Open a photo, take one, or try the example. The app focuses on the main subject by itself (Vision's subject detection, then saliency, then the nearest part of the depth map); tap anything else to make it the sharp spot. Hold the compare button on the photo to see the original.

Pick a **look**: Portrait, Natural, Dreamy, Swirl, Night lights, Silky, Soft glow, Movie, Vintage or Melt. Each look is one real lens from the catalogue (see `App/LensLooks.swift`), shown with a sample rendered through it. **All lenses** opens the full catalogue of 50, grouped by type and searchable, each with the same sample rendered through that lens. **Background blur** is an aperture dial: the lens's own third stops from f/16 (Less) to wide open (More), with the f-number shown beside it and a haptic click at each stop. Lenses with a soft-focus or defocus control get a second slider. When everything in a photo is far away (less than 0.12 dioptres of depth), a tip explains that there is little to blur.

The editor is styled like a camera and fits on one screen in portrait: a yellow focus box that clicks when you tap, a light tap when the depth map is ready, a shutter click and blink when you save, and a success or error tap when saving finishes.

The menu holds **Zoom like the real lens**, which crops the photo to the lens's field of view, so an 85 mm lens shows what an 85 mm lens would; with it on you can drag the lens's view around the photo. Off, the default, keeps the photo's framing and the lens behaves as if it covered a larger format. The menu also shows the depth map and a short How it works page.

Subjects closer than a lens's own minimum focus distance still come into focus, as with an extension tube, down to 2.5 focal lengths.

"Real lens" under the look opens the lens profile: the cross-section traced from the patent, a bokeh chart across the frame and through depth, corner falloff and distortion, and the patent source.

`Scripts/LookThumbs.swift` renders the look samples and the welcome screen's before/after image from a synthetic scene; run it with a fourth argument `lenses` for the 50 lens previews. Copy the results into `App/Looks/`.

```bash
mkdir -p .work/looks && xcrun -sdk macosx metal -O3 -o .work/lens.metallib App/LensKernel.metal && swiftc -O -parse-as-library -o .work/look-thumbs App/LensCatalog.swift App/OpticalSystem.swift App/PSFBaker.swift App/LensRenderer.swift App/ImageDecoder.swift App/DepthEstimator.swift Scripts/LookThumbs.swift && .work/look-thumbs App/LensCatalog.json .work/lens.metallib .work/looks && .work/look-thumbs App/LensCatalog.json .work/lens.metallib .work/looks lenses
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

`project.yml` signs with the free Personal Team `KFSA489TKA`. To use another team, change `DEVELOPMENT_TEAM` and the `com.kfsa489tka` bundle ID prefix, since bundle IDs must be unique, then run `xcodegen generate`. Build the model first (see below). With the iPhone plugged in and unlocked, build and install from the workspace:

```bash
xcodebuild -project DepthLens.xcodeproj -scheme DepthLens -configuration Release -destination 'id=<iPhone UDID>' -derivedDataPath .work/DeviceBuild -allowProvisioningUpdates -allowProvisioningDeviceRegistration build -quiet && xcrun devicectl device install app --device '<iPhone UDID>' .work/DeviceBuild/Build/Products/Release-iphoneos/DepthLens.app
```

`xcrun devicectl list devices` shows the UDID. Apps signed by a free team stop opening after 7 days; run the command again to renew the signature. You can also open `DepthLens.xcodeproj` in Xcode, select your iPhone and run. The project targets iOS 18 or later. Run `xcodegen generate` after adding source files or changing `project.yml`.

The converted model is not in the repository, because its 105 MB weights file is over GitHub's file size limit. Build it on an Apple silicon Mac before the first app build: install `uv` and run:

```bash
./Scripts/prepare-model.sh
```

## Model

The bundled Core ML package is 101 MiB with FP32 weights, shared by four input sizes. The app runs one depth prediction per photo at 1536 × 1152 or 1152 × 1536, about the resolution it renders the blur at, and reuses it for every lens, aperture and focus change; Depth Pro 2 resolves finer edges at larger input sizes. If that size fails, it falls back to 512 × 384. On an M-series Mac the large size takes about 150 ms (512 × 384 takes 8 ms). [Depth Pro 2](https://github.com/apple-aiml-research/ml-depth-pro-2)

Apple limits the model and its derivatives to non-commercial scientific research and academic development. [Model license](Model/LICENSE_MODEL.txt)
