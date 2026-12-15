# Fantastic Video Converter

macOS (13+) drag & drop video converter in Swift (formerly *Fantastic Video Compressor*). Drop video files or
whole folders onto the window (or the Dock icon): each video is re-encoded to **H.265 (HEVC)**, optionally with
colour correction and a LUT.

* Encoding uses AVFoundation + VideoToolbox: **hardware-accelerated on Apple Silicon (M1 and newer)**.
* Defaults follow HandBrake's "H.265 Apple VideoToolbox" presets: constant quality 65, AAC 160 kbps.
* Modern sidebar layout: **Queue** (thumbnails, progress), **Encoding**, **Colour & LUT**.
  Drop files anywhere in the window.
* Several files are converted at the same time (1–6, default 2); files added during conversion start
  as soon as a slot is free.
* **Encoding** tab: constant quality or average bitrate, max height (4K / 1440p / 1080p / 720p / 480p),
  audio AAC kbps or copy without re-encoding, metadata on/off, and what to do with the result:
  * replace the original (the original goes to the Trash; without colour changes only if the result is smaller), or
  * save a copy next to it as `name_converted.ext`.
* **Colour & LUT** tab:
  * LUT library: add `.cube` files (3D or 1D, Adobe / DaVinci Resolve format, any `DOMAIN_MIN/MAX`) with
    *Add…* or by dropping them onto the window. They are stored in
    `~/Library/Application Support/Fantastic Video Converter/LUTs`. LUT intensity 0–100 %.
  * Basic correction: exposure, contrast, highlights, shadows, saturation, vibrance, temperature, tint
    (double-click a name to reset it).
  * Live preview to the right of the controls: any frame of a chosen video (or one from the queue),
    after / before / split-screen comparison with a draggable divider. The preview frame is decoded and
    graded exactly like the export (same pixel format, colour space and LUT path).
  * "Save variant next to the original": graded results are written as `name 1.ext`, `name 2.ext` …
    and the original is never replaced (on by default).
  * Basic correction is applied first, then the LUT, in the video's own colour space (Rec.709 / HLG / PQ).
* Resolution and frame rate are kept unless a max height is chosen.
* Tags are preserved: QuickTime / iTunes metadata (creation date, GPS location, camera make/model …);
  file created / modified dates are kept as well.
* HDR (HLG / PQ) sources stay 10-bit with their color tags.
* Formats: MP4, MOV, M4V.

## Build

```bash
./scripts/build_app.sh
open "build/Fantastic Video Converter.app"
```

No external tools are required. CI (`.github/workflows/build.yml`) builds a `.dmg` and `.zip` artifact.
