# Fantastic Video Compressor

macOS (13+) drag & drop video compressor in Swift. Drop video files or whole folders onto the window
(or the Dock icon): each video is re-encoded to **H.265 (HEVC)**, the compressed file replaces the
original, and the original goes to the Trash.

* Encoding uses AVFoundation + VideoToolbox: **hardware-accelerated on Apple Silicon (M1 and newer)**.
* Defaults follow HandBrake's "H.265 Apple VideoToolbox" presets: constant quality 65, AAC 160 kbps.
* Adjustable in the window: constant quality or average bitrate, max height (4K / 1440p / 1080p / 720p / 480p),
  audio AAC kbps or copy without re-encoding.
* Resolution and frame rate are kept unless a max height is chosen.
* Tags are preserved: QuickTime / iTunes metadata (creation date, GPS location, camera make/model …);
  file created / modified dates are kept as well.
* HDR (HLG / PQ) sources stay 10-bit with their color tags.
* **Preview & color / LUT** window: open a clip, load a `.cube` LUT (3D, or 1D which is expanded) and adjust
  LUT strength, exposure, white balance, contrast and saturation with a live preview (Core Image on the GPU).
  Hold "Оригинал" to compare. When "Применять к сжатию видео" is on, the same correction is baked into every
  exported video (encoded as SDR Rec.709, 8-bit). Double-click a file in the list to preview it.
* If the result is not smaller, the original is left untouched.
* Formats: MP4, MOV, M4V.

## Build

```bash
./scripts/build_app.sh
open "build/Fantastic Video Compressor.app"
```

No external tools are required. CI (`.github/workflows/build.yml`) builds a `.dmg` and `.zip` artifact.
