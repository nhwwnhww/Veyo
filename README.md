# Veyo (微影)

Native macOS (14+) Apple Silicon RAW photo & 10-bit video editor built with Swift, SwiftUI, Core Image, and Metal.

> Localized display name: **Veyo** (English) / **微影** (Simplified Chinese via `zh-Hans.lproj/InfoPlist.strings`).

## Overview

**Veyo（微影）** unifies a Lightroom-style RAW photography workflow and a Premiere Pro + DaVinci Resolve-style 10-bit video editing/grading pipeline under a single project catalog (`Photo | Video` global mode switch in the top toolbar).

### Core Highlights
- **Apple Silicon Metal 16-bit Wide-Gamut Photo Pipeline**:
  - Unified-memory zero-copy LibRaw compute decoding (`MTLBuffer(storageMode: .shared)` → `.rgba16Float`) outputting linear ProPhoto RGB (`output_color = 4`) transformed via Bradford-adapted 3×3 matrix into `extendedLinearDisplayP3`.
  - Non-clamping analytic filmic curves, extended-linear GPU Tone Curve & analytic GPU HSL preserving highlight headroom (`> 1.0`), and exact-ROI `LensCorrectionCIKernel` (Adobe LCP & Lensfun).
  - On-demand triple-buffered `MTKView` (`InFlightFrameGate`), `GradedCanvasCache` for zero-recompute pan/zoom, Vision/CoreImage AI Smart Masking, 3-level `PreviewPyramidStore`, History Undo/Redo, and `Cmd+A` Select All.
- **C-Log 3 / 10-bit 4:2:2 HEVC Video Workflow**:
  - Zero-copy 10-bit Metal grading pipeline (Input/Output CST for Canon Log 3 & Cinema Gamut, tetrahedral/trilinear `.cube` 3D LUTs, DaVinci-style Primary Wheels, Luma/RGB Curves, HSL, and Look Presets).
  - Real-time GPU scopes (`Waveform`, `RGB Overlay`, `RGB Parade`, `Vectorscope`), dual-track **V1 / A1 + Audio** timeline backed by `AVMutableComposition`, interactive non-destructive Crop, and VideoToolbox hardware export to **10-bit HEVC (H.265)** and **Apple ProRes 422**.
- **External Drive Auto-Reconnect & Batch Relink**:
  - Automatic `NSWorkspace` volume mount/unmount monitoring (`VolumeMonitor` with 400ms debounce) off `@MainActor` that refreshes stale Security-Scoped Bookmarks and restores missing Photos & Video clips as soon as an external drive reconnects.
  - Recursive batch `MediaRelinkEngine` with byte-size & deepest parent-directory suffix disambiguation (skipping `.Trash`, `node_modules`, and hidden folders), exFAT/NTFS bookmark fallback, and single-card relink that automatically matches nearby missing sibling files while preserving all `EditSettings`, AI masks, ratings, flags, sidecars, and video grades.
- **Seamless Project Compatibility**:
  - Reads and updates existing `Moving Data` and legacy `RawLab Data` workspaces in place alongside new `Veyo Data` folders without modifying original RAW/video media files.

## Requirements & Build Commands

Development builds require LibRaw installed via Homebrew:

```bash
brew install libraw
```

Release `.app` and `.dmg` builds bundle `libraw` and its transitive dynamic libraries inside `Veyo.app/Contents/Frameworks/` so end users do not need Homebrew installed.

- **Build (Debug)**: `swift build --disable-sandbox`
- **Test**: `swift test --disable-sandbox`
- **Lint**: `./scripts/lint.sh`
- **Release Bundle & DMG**: `./scripts/build_app.sh`
  - Produces `dist/Veyo.app` (ad-hoc signed, standalone frameworks)
  - Packages `dist/Veyo-1.0.0-macOS-arm64.dmg`
  - Generates `dist/Veyo-1.0.0-macOS-arm64.dmg.sha256`

## Domain Invariants (Not Enforceable by Compiler/Lint)
- **LibRaw black level & wide-gamut input**: LibRaw 0.22.3 reports `black = 0` for Canon EOS R6 V; `LibRawDecoder` measures the optical black border (`~512`), outputs linear ProPhoto RGB (`output_color = 4`, `gamm = (1, 1)`), converts directly to `extendedLinearDisplayP3` via a Bradford-adapted 3×3 Metal compute matrix without clamping, and applies Canon Standard exposure headroom + non-clamping analytic filmic curve.
- **Extended-linear Display P3 CoreImage pipeline**: `RenderContext.shared` uses `extendedLinearDisplayP3` (`RGBAh`) end-to-end without mid-pipeline sRGB `[0, 1]` clamping, while the canvas stays SDR Display P3 (`.rgba16Float`, no EDR). Preserve unclipped linear headroom across `EditPipeline` stages; identity settings (`EditSettings.default`) must remain a no-op.
- **Zero-copy 10-bit Video Metal pipeline**: Keep `Sources/VideoEngine/Render` & `Playback` free of CPU pixel copies (`CGImage`/`NSImage`/`CIImage`/`CVPixelBufferLockBaseAddress`) and 8-bit downgrades; maintain `.rgba16Float` grading targets, 16-byte alignment for `GradingUniforms`, and shared `VideoViewportGeometry` Aspect-Fit math between `VideoMetalRenderer` and `VideoCropOverlayView`.
- **Catalog & sidecar isolation**: Persist project state in `<Data Folder>/catalog.json` (`Veyo Data`, or existing `Moving Data` / `RawLab Data`) + `Cache/thumbnails/` using original file references & security-scoped bookmarks (never copy original RAWs/videos or write sidecars into media folders).
- **Safe deletion & UI threading**: Delete via `FileManager.default.trashItem`; keep decode/render, file probing, bookmark resolution, and relink scanning off `@MainActor`.
