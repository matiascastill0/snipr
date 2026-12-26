# Changelog

All notable changes to Snipr are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Curved borders and presentation framing (`M` shortcut and Menu Bar default): `Curvo` (12 pt rounded corners with transparent background), `Grafito`, `Claro`, `Océano` (28 pt padded shadow cards), and `Clásico`.
- Live curved selection preview in `SelectionAndCanvasView` and automatic white-matte compositing when exporting transparent rounded captures to JPEG.
- Iterative Ramer–Douglas–Peucker polyline simplification (`StrokeSimplifier`) for freehand pen and highlighter strokes (`epsilon = 0.8 pt`).
- Architecture and performance reference in `docs/ARCHITECTURE.md`.

### Changed
- Merged `Curvo` rounded clipping into a single premultiplied BGRA pass in `AnnotationRenderer`, removing a second full-image context allocation.
- Scoped `CoreImage` blur/pixelate passes to a padded Region of Interest (ROI) and upgraded the CPU Gaussian fallback to SIMD-accelerated `Accelerate.vImageBoxConvolve_ARGB8888`.
- Switched clipboard copy (`⌘C`) to eager PNG + lazy LZW-compressed TIFF via `NSPasteboardItemDataProvider`.
- Rewrote `ToastHUDWindow` in pure AppKit (`NSVisualEffectView` + `NSTextField`) to avoid loading SwiftUI at app launch.
- Enabled `-Xswiftc -Osize`, `-Xlinker -dead_strip`, `strip -u -r`, and lossless `zlib`-9 `.icns` packing in `scripts/bundle.sh`, reducing `Snipr.app` from 1.9 MB to **816 KB** (644 KB binary).

### Fixed
- Scoped resize-handle drag gestures before layout positioning in `SelectionAndCanvasView` so handles no longer intercept canvas drawing.
- Disabled `NSHostingView` safe-area insets and automatic window sizing to eliminate overlay offset on notched displays.
- Replaced cooperative `NSApplication.shared.activate()` with `NSApp.activate(ignoringOtherApps: true)` for `.accessory` focus behavior, bypassed stale `CGPreflightScreenCaptureAccess` caching, and added `applicationShouldHandleReopen` support.
- Switched `AppDelegate.relaunchSelf()` to `async` `NSWorkspace.shared.openApplication`, fixing a Swift 6 `@MainActor` assertion crash on background LaunchServices completion queues.

## [1.1.0] - 2026-12-25

### Added
- Auto-numbered step badges (`N`) rendered via `CoreText` and synchronized with undo/redo.
- Inline floating text annotations (`T`) with IME-aware focus handling and Unicode Bidi/C1/Zalgo sanitization.
- Offline on-device OCR (`O`) via Apple `Vision` (`VNRecognizeTextRequest`), rendering active redactions before recognition.
- Quick Save (`⇧⌘S`) with remembered directory, ancestor-symlink validation, and atomic POSIX exclusive writes (`O_DIRECTORY | O_NOFOLLOW` + `O_CREAT | O_EXCL | O_NOFOLLOW`, `0600`).
- Native Launch at Login (`SMAppService.mainApp`), single-instance guard, and atomic symlink-safe installer (`scripts/install.sh`).

### Changed
- Switched `NSPopover`, `CaptureOverlayController`, and `ToastHUDWindow` to lazy instantiation/teardown and added `AnnotationRenderer.releaseCachedResources()`.
- Changed default redaction mode to irreversible `Sólido`.
- Dismisses the `.screenSaver` overlay automatically on `NSApplication.didResignActiveNotification`.
- Pinned GitHub Actions to 40-char commit SHAs with `persist-credentials: false` and `timeout-minutes: 20`.

## [1.0.0] - 2026-12-25

### Added
- Initial native macOS menu bar utility built in Swift 6 with zero third-party dependencies.
- Instant frozen-screen capture via `ScreenCaptureKit` (`SCScreenshotManager`) and global `⌘⇧2` hotkey via `Carbon.HIToolbox`.
- In-place overlay editor with rectangle, arrow, pen, highlighter, blur/pixelate, undo/redo, 144 DPI Retina clipboard copy, and PNG/JPEG/HEIC/TIFF export.
- Xcode-free release bundler (`scripts/bundle.sh`) with Hardened Runtime signing and Swift Testing unit suite.
