# Architecture

Snipr is organized as a Swift 6 package with two main targets so all rendering, geometry, OCR, and export code can be tested headlessly without instantiating AppKit windows:

```text
Snipr/
├── Package.swift
├── Sources/
│   ├── SniprCore/
│   │   ├── Models/
│   │   │   ├── Annotation.swift            # Value types, PresentationStyle, CapturePreferences
│   │   │   ├── AnnotationHistory.swift     # Immutable undo/redo stack
│   │   │   ├── Protocols.swift             # ScreenCapturing, AnnotationRendering, ImageExporting, TextRecognizing
│   │   │   └── StrokeSimplifier.swift      # Iterative Ramer–Douglas–Peucker (O(n log n))
│   │   ├── Capture/
│   │   │   └── ScreenCaptureService.swift  # ScreenCaptureKit display freeze (excludes Snipr)
│   │   ├── Hotkeys/
│   │   │   └── GlobalHotkeyManager.swift   # @MainActor Carbon HIToolbox wrapper (WeakBox registry)
│   │   ├── Rendering/
│   │   │   └── AnnotationRenderer.swift    # CoreGraphics, CoreText, CoreImage ROI + Accelerate vImage
│   │   ├── OCR/
│   │   │   └── TextRecognitionService.swift# In-memory Vision text recognition
│   │   ├── Export/
│   │   │   └── ImageExporter.swift         # ImageIO (PNG/JPEG/HEIC/TIFF), lazy TIFF clipboard, POSIX Quick Save
│   │   └── System/
│   │       └── LaunchAtLoginManager.swift  # SMAppService.mainApp wrapper
│   └── Snipr/
│       ├── App/                            # @main entry, single-instance guard, AppDelegate, SniprState
│       ├── Overlay/                        # NSPanel overlay, split 120fps Canvas, HUD toolbar, pure-AppKit toast
│       └── MenuBar/                        # Lazy NSPopover preferences view
├── Tests/SniprTests/                       # 40 Swift Testing unit tests
├── scripts/
│   ├── bundle.sh                           # -Osize build, dead_strip, strip, zlib-9 .icns, Hardened Runtime sign
│   └── install.sh                          # Symlink-safe atomic installer to /Applications/Snipr.app
└── assets/                                 # Geometric SVG marks
```

## Capture-to-export pipeline

```mermaid
flowchart LR
    HK["Carbon Hotkey<br/>(⌘⇧2)"] --> AD["AppDelegate"]
    MB["NSStatusItem<br/>(lazy popover)"] --> AD
    AD --> SC["ScreenCaptureKit<br/>(Display P3 Retina)"]
    SC --> OV["NSPanel (.screenSaver)<br/>Split Canvas (committed + draft)"]
    OV -->|"⌘C / ⌘S / ⇧⌘S"| AR["AnnotationRenderer<br/>(off-main Task.detached)"]
    OV -->|"O (OCR)"| OCR["AnnotationRenderer (redactions)<br/>→ VisionTextRecognitionService"]
    AR --> EX["ImageExporter<br/>(144 DPI PNG / lazy TIFF / POSIX 0600)"]
    EX --> HUD["ToastHUDWindow<br/>(pure AppKit NSVisualEffectView)"]
```

## Key engineering decisions

### 1. Coordinate space alignment
SwiftUI `Canvas`, mouse drag locations, and `CGImage.cropping(to:)` all use a **top-left** origin, while `CGContext` and `CIImage` use a **bottom-left** origin.

- All annotations and `cropRect` are stored in **top-left logical display points** (`0...displaySize`). This keeps annotations anchored to screen pixels even when the selection box is resized afterward.
- `AnnotationRenderer` floors/ceils `cropRect` to integral pixel bounds (`pixelCropRect`), computes `effectiveCropOrigin = pixelCropRect.min / scale`, and flips `CGContext` once for vector drawing (`translate(0, height) -> scale(scaleX, -scaleY) -> translate(-effectiveCropOrigin)`).
- CoreText glyphs (`.step` and `.text`) apply a local vertical unflip (`scale(1, -1)` + `textMatrix = .identity`) at each baseline so text renders right-side-up inside the flipped vector coordinate space.

### 2. Rendering & memory optimizations
- **Single-pass curved borders:** When `PresentationStyle == .rounded`, `AnnotationRenderer` clips the primary premultiplied BGRA context to the rounded rectangle path up front, avoiding a second full-image context allocation and bitmap copy. Framed styles (`.graphite`, `.pearl`, `.ocean`) composite the flattened crop onto an opaque BGRX card with a layered drop shadow.
- **ROI-scoped blur + `vImage` SIMD fallback:** `makeCoreImageBlurredPatch` crops only a padded Region of Interest (`2×` scale for pixelate, `3×` radius for Gaussian) before creating the `CIImage`, reducing pixel work from `O(W_screen × H_screen)` to `O(W_blur × H_blur)`. If GPU `CIContext` is unavailable, `makeCPUBlurredPatch` runs 3-pass `Accelerate.vImageBoxConvolve_ARGB8888` (ARM NEON) with a scalar fallback.
- **Iterative Ramer–Douglas–Peucker:** `StrokeSimplifier.simplify` runs on freehand `.pen` and `.highlighter` strokes on mouse-up (`epsilon = 0.8 pt`), using an explicit index stack and squared perpendicular distance (no `sqrt`, no recursion overflow) to drop ~70–85% of redundant 120 Hz points.
- **Split SwiftUI canvases:** `SelectionAndCanvasView` separates `committedAnnotationCanvas` (`history.items`) from `draftAnnotationCanvas` (`draftAnnotation`) so active strokes redraw in `O(1)` without re-tessellating prior strokes or regenerating cached blur previews.

### 3. Idle lifecycle & binary size
- **Zero-resource idle:** At rest, only `NSStatusItem` and one Carbon `EventHotKeyRef` exist. `NSPopover`, `CaptureOverlayController`, and `ToastHUDWindow` are created on demand and explicitly torn down on close. `ToastHUDWindow` uses pure AppKit (`NSVisualEffectView` + `NSTextField`) so launching the app does not eagerly load SwiftUI's runtime.
- **Lazy Metal teardown:** `AnnotationRenderer` lazily allocates its `CIContext` on the first blur render and drops it via `releaseCachedResources()` once copy/save completes.
- **Lazy TIFF clipboard promise:** `⌘C` encodes only PNG off the main thread and registers a `LazyTIFFPasteboardProvider` (`NSPasteboardItemDataProvider`) backed by those compact PNG bytes. TIFF LZW is generated only if a legacy target app explicitly asks for `.tiff`, and the bytes are released in `pasteboardFinishedWithDataProvider`.
- **Sub-1 MB bundle (`scripts/bundle.sh`):** Release builds compile with `-Xswiftc -Osize -Xlinker -dead_strip`, strip local Mach-O symbols with `strip -u -r`, and pack lossless `zlib`-level-9 PNG chunks directly into a standard 10-size Retina `.icns` container before ad-hoc signing with `--options runtime`.

### 4. Carbon hotkey lifetime without raw `Unmanaged` pointers
`GlobalHotkeyManager` is isolated to `@MainActor`. Instead of passing `Unmanaged.passUnretained(self)` through Carbon's C `userData` pointer (which risks use-after-free if an instance deallocates off the main thread), each registration receives a unique `UInt32` hotkey ID mapped to a weak-box entry in a `@MainActor` dictionary. `deinit` dispatches Carbon teardown safely to the main queue when needed.
