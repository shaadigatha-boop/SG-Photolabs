# ShaadiGatha PhotoLab — a photo editor for iPhone

A native SwiftUI + Core Image photo editor for iOS 17+. Editing is non-destructive: your
originals are imported into the app and never modified. Edits are stored as settings and
re-applied when you view or export. The home-screen name is **ShaadiGatha**.

## Features

| Area | What it does |
|---|---|
| **Library** | Import from Photos or the **Files app** (RAW/DNG/ProRAW, HEIC, JPEG). Grid with RAW, "edited", star and flag badges. Multi-select. |
| **Organize** | **Albums** (create, rename, delete; a photo can be in several). **Star ratings** (1–5) and **Pick / Reject flags**. Filter the grid by rating, flag or edited only. |
| **Virtual copies** | Make extra versions of a photo that share the same original file but have their own edits. |
| **Sync editing** | Select several photos and tap Sync: the editor opens on the first one and every change you make is applied to the others as you go. |
| **Presets** | 13 built-in looks with live thumbnails of your photo. **Amount** slider (0–150%) for the active preset. Save your own presets and choose which groups they include. |
| **Copy from previous** | "Previous" applies the edits from the last photo you edited. |
| **Copy / paste edits** | Copy chosen groups (Light, Color, Curve, Effects, Detail, Mixer, Grading, Crop, Lens, LUT & Film, Border, Masks, Healing) and paste them onto one or many selected photos. Apply a preset to many photos at once. |
| **Crop** | Free or fixed ratios, drag corners or move, straighten ±45° with **Auto Straighten** (finds the horizon), rotate 90°, flip. **Perspective**: Vertical and Horizontal keystone correction. **Lens**: Distortion, Vignetting and Chromatic Aberration. |
| **Edit** | **Auto** tone, **white balance eyedropper**, Light, Color, Effects (Texture, Clarity, Dehaze, Vignette, Grain), Detail (Sharpening, Noise Reduction). |
| **Tone Curve** | Point curve for RGB and for Red, Green and Blue, drawn over the histogram. Tap to add a point, drag to move, drag far up/down to remove. |
| **Color Mixer** | Hue / Saturation / Luminance for 8 color bands. **Point Color**: pick a color with the eyedropper and shift just that color. |
| **Color Grading** | Shadows, Midtones, Highlights and Global wheels, plus Blending and Balance. |
| **Masking** | Select Subject / Background (on-device AI), **Select Sky**, select an object by tapping it, **Brush** masks, Radial and Linear gradients, each with its own adjustments. **Add to / subtract from** any mask with another shape, and paint or erase on any mask with the brush. |
| **Healing** | **Heal**: tap a blemish; a matching source patch is chosen and color-matched automatically. **Clone**: copies a patch exactly. **Remove**: paint over an object to replace it with a matched patch. Drag the source to change it. |
| **Viewing** | Pinch to zoom (up to 600%), drag to pan, tap the zoom badge to fit. **Before/After split** with a draggable divider, or hold the compare button. **Histogram** with **clipping warnings** (red = blown highlights, blue = crushed shadows). |
| **Looks** | **Import 3D LUTs** (.cube files) from Files, with an Amount slider. **Film**: Fade, Halation, Bloom, Light Leak (with position), Grain and Grain Size. **Borders**: Even, Instant, 1:1 or 4:5 padded frames in any color. |
| **History & snapshots** | Undo/redo plus a **history list**: tap any step to jump back to it. **Snapshots**: save named versions of your edits and go back to them any time. |
| **Export a copy** | JPEG or HEIC, quality, size (full / 4096 / 2048 / 1080). **Keeps camera info** (EXIF) with an option to remove location. **Watermark** with text or your logo, position, size and opacity. **Export presets** (Full Quality, Instagram, Web 2048, Client Proof, plus your own). Save to Photos or share. Works for many photos at once. |

## Build and install (Mac)

Requirements: a Mac with **Xcode 16 or newer**, an iPhone on **iOS 17 or newer**, and an Apple ID.

### Option A: run straight from Xcode (simplest)

1. Open `ShaadiGathaPhotoLab.xcodeproj`.
2. Select the **ShaadiGathaPhotoLab** target › **Signing & Capabilities**. Choose your **Team** (your Apple ID; add it in Xcode › Settings › Accounts if needed).
3. Change **Bundle Identifier** from `com.example.shaadigatha.photolab` to something unique, e.g. `com.yourname.shaadigatha.photolab`.
4. Plug in your iPhone, pick it as the run destination, and press **Run** (⌘R).
5. On the iPhone, first launch only: Settings › General › VPN & Device Management › trust your developer certificate. If asked, turn on Settings › Privacy & Security › Developer Mode.

With a free Apple ID the app works for 7 days; press Run again to refresh it.

### Option B: produce an `.ipa` file

```bash
chmod +x scripts/build-ipa.sh
./scripts/build-ipa.sh
```

This creates an unsigned `ShaadiGathaPhotoLab.ipa`. Install it with **Sideloadly** or **AltStore**, which sign it with your Apple ID during install.
With a paid Apple Developer account you can instead use Xcode › Product › Archive › Distribute App.

### If the project doesn't open

`ShaadiGathaPhotoLab.xcodeproj` uses Xcode 16's folder-synced format. On older Xcode, install XcodeGen (`brew install xcodegen`) and run `xcodegen` in this folder to regenerate the project from `project.yml`.

## App icon

`Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png`: a gold camera aperture with a sparkle, inside a mandala ring of gold dots, on wedding crimson. Xcode makes every icon size from this single 1024 px image. To use your own icon, replace that PNG (1024×1024, no transparency).

## Project layout

```
ShaadiGathaPhotoLab/
  ShaadiGathaPhotoLabApp.swift  App entry
  Assets.xcassets/              App icon
  Models/                       EditSettings, looks/film/border, export options, history, presets, library items and albums
  Stores/                       Library (files + JSON index), user presets, LUTs, export presets
  Engine/
    RenderEngine.swift          The Core Image pipeline, clipping overlay
    ColorLUT.swift              Tone curve, color mixer, point color and grading as a 3D LUT
    Histogram.swift             Histogram and clipping stats
    AutoTone.swift              Auto tone suggestions
    SkyDetector.swift           Sky selection
    StrokeRasterizer.swift      Brush strokes and Remove areas as masks
    GeometryTools.swift         Lens corrections, perspective, horizon detection
    ImageLoader.swift           RAW (CIRAWFilter) and JPEG/HEIC loading
    MaskService.swift           Vision subject / object detection
    PixelSampler.swift          Eyedropper sampling and healing source search
    CubeLUT.swift               .cube LUT parsing and storage
    FilmEffects.swift           LUT looks, fade/halation/bloom/light leak, borders, watermark
    Exporter.swift              Full-resolution export, metadata, save to Photos, thumbnails
  Editor/                       Editor screen, tool panels (incl. Looks), on-image overlays, history and snapshots
  Library/                      Library grid and selection actions
  Sheets/                       Copy edits, save preset, preset picker, export
  Components/                   Slider, color wheel, zoomable canvas, histogram, curve editor
```

Pipeline order: lens vignetting/fringing → heal/clone/remove → light → color → curve/mixer/point color/grading → imported LUT → effects → detail → masks → rotate/flip → lens distortion → perspective → straighten → crop → vignette → film effects → grain → border. The watermark is added only on export.

## Known limitations

- Healing, masking and the eyedroppers show the photo uncropped while you use them, so taps map exactly onto the original.
- Sky selection works from color and smoothness, not a trained model: it is best on clear or overcast skies and may need a brush touch-up around trees or busy horizons.
- Remove copies one matched patch from nearby, so it works best on small or medium objects against even backgrounds.
- AI masks are computed on a 1600 px version of the photo and scaled up on export, so subject edges are a little soft on very large exports.
- Film effects and borders are hidden while you use Crop, Healing or Masking, and LUT thumbnails show the LUT alone.
- Dragging the custom border color picker adds a history step for each color change.
