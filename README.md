<p align="left">
  <img src="Resources/Assets/veyo-logo.png" alt="Veyo Logo" width="96" />
</p>

# Veyo (微影)

![Version](https://img.shields.io/badge/version-v1.1.1-blue) ![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20(Apple%20Silicon)-lightgrey)

Native macOS (14+) Apple Silicon RAW photo & 10-bit video editor built with Swift, SwiftUI, Core Image, and Metal.

> **Latest Release (`v1.1.1`)**: Download `Veyo-1.1.1-macOS-arm64.dmg` (verified via `Veyo-1.1.1-macOS-arm64.dmg.sha256`) from GitHub Releases.  
> Localized display name: **Veyo** (English) / **微影** (Simplified Chinese via `zh-Hans.lproj/InfoPlist.strings`).

## Overview

**Veyo（微影）** unifies a Lightroom-style RAW photography workflow and a Premiere Pro + DaVinci Resolve-style 10-bit video editing/grading pipeline under a single project catalog (`Photo | Video` global mode switch in the top toolbar).

### Core Highlights
- **Unified Photo & Video Library Organization**:
  - **Shared Filter & Sort Toolbar**: Identical `[ Date | Imported ] [ ↑/↓ ]  |  Rating [ ≥ / = ] ☆☆☆☆☆ (Clear)  |  [ All | Available | Missing ]` controls across Photo Library and Video Library with independent `UserDefaults` persistence (`LibraryFilterPreferencesStore`) and smooth migration of legacy `rating` sort preferences to `Date`.
  - **Availability & Multi-View Sync**: Filter by online/missing media status alongside `≥` / `=` star rating matching (including `0`–`5` keyboard rating and card stars in Video mode); ordering stays synchronized across Photo Library, Filmstrip, Develop navigation, Video Library, Clips Strip, and the narrow-sidebar Video `Media Bin`.
- **Apple Silicon Metal 16-bit Wide-Gamut Photo Pipeline**:
  - Unified-memory zero-copy LibRaw compute decoding (`MTLBuffer(storageMode: .shared)` → `.rgba16Float`) outputting linear ProPhoto RGB (`output_color = 4`) transformed via Bradford-adapted 3×3 matrix into `extendedLinearDisplayP3`.
  - Non-clamping analytic filmic curves, extended-linear GPU color/detail processing preserving highlight headroom (`> 1.0`), and exact-ROI `LensCorrectionCIKernel` (Adobe LCP & Lensfun).
  - **Tone Curve**: Parametric Curve (`Highlights` / `Lights` / `Darks` / `Shadows`) and 4-channel Point Curve (`RGB` / `Red` / `Green` / `Blue`) with Targeted Adjustment Tool (TAT), background reference curve, `Refine Saturation` (0–100 to prevent over-saturation under contrast), `Input / Output` numeric controls, and built-in presets (`Linear`, `Medium Contrast`, `Strong Contrast`).
  - **Color Mixer**: Dual-tab `Mixer` (8-color analytic GPU HSL) + `Point Color` (eyedropper sampling up to 8 independent swatches, 2D Hue/Saturation shift grid, Luminance shift bar, multi-dimensional `Range` with Hue / Saturation / Luminance sub-ranges, and `Visualize Range` grayscale mask preview).
  - **Color Grading**: `Shadows` / `Midtones` / `Highlights` 3-way view, single-wheel precision view, and `Global` wheel, each with an independent luminance slider and per-wheel eye toggle, plus global `Blending` and `Balance`.
  - **Detail**: Interactive `1:1` real-time loupe with crosshair picker and drag-to-pan, Sharpening (`Amount`, `Radius`, `Detail`, `Masking` with `Option`-hold B&W edge mask preview), and Luminance / Color Noise Reduction.
  - **Unified Develop Experience**: Independent panel bypass eye toggles (`Tone Curve`, `Color Mixer`, `Color Grading`, `Detail`), two-finger trackpad horizontal slider scrubbing (`TrackpadScrubEngine`), on-demand triple-buffered `MTKView` (`InFlightFrameGate`), `GradedCanvasCache` for zero-recompute pan/zoom, Vision/CoreImage AI Smart Masking, 3-level `PreviewPyramidStore`, `Cmd+A` Select All, and full integration across `History`, `Presets`, `Sync...` (`Synchronize Settings`), and non-destructive export.
- **C-Log 3 / 10-bit 4:2:2 HEVC Video Workflow**:
  - Zero-copy 10-bit Metal grading pipeline (Input/Output CST for Canon Log 3 & Cinema Gamut, tetrahedral/trilinear `.cube` 3D LUTs, DaVinci-style Primary Wheels, Luma/RGB Curves, HSL, and Look Presets).
  - Real-time GPU scopes (`Waveform`, `RGB Overlay`, `RGB Parade`, `Vectorscope`), dual-track **V1 / A1 + Audio** timeline backed by `AVMutableComposition`, interactive non-destructive Crop, and VideoToolbox hardware export to **10-bit HEVC (H.265)** and **Apple ProRes 422**.
- **External Drive Auto-Reconnect & Batch Relink**:
  - Automatic `NSWorkspace` volume mount/unmount monitoring (`VolumeMonitor` with 400ms debounce) off `@MainActor` that refreshes stale Security-Scoped Bookmarks and restores missing Photos & Video clips as soon as an external drive reconnects.
  - Recursive batch `MediaRelinkEngine` with byte-size & deepest parent-directory suffix disambiguation (skipping `.Trash`, `node_modules`, and hidden folders), exFAT/NTFS bookmark fallback, and single-card relink that automatically matches nearby missing sibling files while preserving all `EditSettings`, AI masks, ratings, sidecars, and video grades.
- **Seamless Project Compatibility**:
  - Fully backward-compatible with v1.0.0 catalogs, sidecars, and presets; reads and updates existing `Moving Data` and legacy `RawLab Data` workspaces in place alongside new `Veyo Data` folders without modifying original RAW/video media files.

## What's New in v1.1.1

- **Unified Photo & Video Library Toolbar**: Standardized both Photo and Video Libraries on `[ Date | Imported ] [ ↑/↓ ] | Rating [ ≥ / = ] ☆☆☆☆☆ | [ All | Available | Missing ]`, with independent per-mode `UserDefaults` persistence, empty-filter `Reset Filters` state, Video `Media Bin` narrow-sidebar adaptation, and automatic migration of legacy `"rating"` sort preferences to `Date`.
- **Developer Rebuild & Restart (`⌃⌥⌘R`)**: Added a local-dev toolbar button & `Veyo -> Rebuild & Restart` menu command backed by `scripts/build_app.sh --quick` incremental builds, one-shot session restoration, and a copyable build-error sheet (automatically hidden in distributed Release `.dmg` builds).

## What's New in v1.1.0

- **Photo Library**: Added `Date` / `Rating` / `Imported` sort controls with ascending/descending toggle (synchronized across Library grid, Filmstrip, and Develop navigation) and `≥` / `=` rating comparison filtering; removed redundant Flag markers.
- **Tone Curve**: Upgraded to Parametric + 4-channel Point Curves (`RGB` / `Red` / `Green` / `Blue`) with TAT, background reference curve, `Refine Saturation` (0–100), `Input / Output` controls, and built-in contrast presets.
- **Color Mixer (`Mixer` & `Point Color`)**: Replaced `Color / HSL` with dual-tab `Mixer` (8-color HSL) and `Point Color` (up to 8 eyedropper swatches, 2D Hue/Saturation grid, Luminance bar, multi-dimensional `Range`, and `Visualize Range`).
- **Color Grading**: Added `Shadows` / `Midtones` / `Highlights` 3-way and `Global` color wheels with per-wheel luminance, eye toggles, `Blending`, and `Balance`.
- **Detail & Panel Bypass**: Added a `1:1` real-time loupe, Sharpening (`Option + Masking` B&W edge preview), Luminance/Color NR, and independent eye bypass toggles across core Develop panels.
- **Compatibility**: Preserves lossless opening of v1.0.0 catalogs, presets, and `Moving Data` / `RawLab Data` workspaces.

## Requirements & Build Commands

Development builds require LibRaw installed via Homebrew:

```bash
brew install libraw
```

Release `.app` and `.dmg` builds bundle `libraw` and its transitive dynamic libraries inside `Veyo.app/Contents/Frameworks/` so end users do not need Homebrew installed.

- **Build (Debug)**: `swift build --disable-sandbox`
- **Test**: `swift test --disable-sandbox`
- **Lint**: `./scripts/lint.sh`
- **Quick Incremental Dev Bundle**: `./scripts/build_app.sh --quick` (fast debug `.app` build for local development)
- **Release Bundle & DMG**: `./scripts/build_app.sh`
  - Produces `dist/Veyo.app` (ad-hoc signed, standalone frameworks)
  - Packages `dist/Veyo-1.1.1-macOS-arm64.dmg`
  - Generates `dist/Veyo-1.1.1-macOS-arm64.dmg.sha256`

## Domain Invariants (Not Enforceable by Compiler/Lint)
- **LibRaw black level & wide-gamut input**: LibRaw 0.22.3 reports `black = 0` for Canon EOS R6 V; `LibRawDecoder` measures the optical black border (`~512`), outputs linear ProPhoto RGB (`output_color = 4`, `gamm = (1, 1)`), converts directly to `extendedLinearDisplayP3` via a Bradford-adapted 3×3 Metal compute matrix without clamping, and applies Canon Standard exposure headroom + non-clamping analytic filmic curve.
- **Extended-linear Display P3 CoreImage pipeline**: `RenderContext.shared` uses `extendedLinearDisplayP3` (`RGBAh`) end-to-end without mid-pipeline sRGB `[0, 1]` clamping, while the canvas stays SDR Display P3 (`.rgba16Float`, no EDR). Preserve unclipped linear headroom across `EditPipeline` stages; identity settings (`EditSettings.default`) must remain a no-op.
- **Zero-copy 10-bit Video Metal pipeline**: Keep `Sources/VideoEngine/Render` & `Playback` free of CPU pixel copies (`CGImage`/`NSImage`/`CIImage`/`CVPixelBufferLockBaseAddress`) and 8-bit downgrades; maintain `.rgba16Float` grading targets, 16-byte alignment for `GradingUniforms`, and shared `VideoViewportGeometry` Aspect-Fit math between `VideoMetalRenderer` and `VideoCropOverlayView`.
- **Catalog & sidecar isolation**: Persist project state in `<Data Folder>/catalog.json` (`Veyo Data`, or existing `Moving Data` / `RawLab Data`) + `Cache/thumbnails/` using original file references & security-scoped bookmarks (never copy original RAWs/videos or write sidecars into media folders).
- **Safe deletion & UI threading**: Delete via `FileManager.default.trashItem`; keep decode/render, file probing, bookmark resolution, and relink scanning off `@MainActor`.
