# Changelog

All notable changes to **Snipr** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.0] - 2026-12-25

### Added
- **Numbered Steps (`N`):** Auto-incrementing Apple-styled circular step badges (`① ② ③`) integrated with Undo/Redo and rendered via `CoreText`.
- **Inline Floating Text (`T`):** Frosted-glass inline text entry with IME-safe keyboard handling, Unicode Bidi/C1/Zalgo sanitization, and high-contrast `CoreText` pill rendering.
- **100% Offline OCR (`O`):** In-memory on-device text extraction via Apple `Vision` (`VNRecognizeTextRequest`) that renders all active redactions before scanning so censored secrets never leak to the clipboard.
- **Hardened Quick Save (`⇧⌘S`) & Remembered Directory:** Full ancestor-symlink validation and atomic POSIX exclusive writes (`O_DIRECTORY | O_NOFOLLOW` + `O_CREAT | O_EXCL | O_NOFOLLOW`, `0600` permissions) immune to TOCTOU races and overwrites.
- Native macOS Launch at Login via `ServiceManagement.SMAppService.mainApp` (`LaunchAtLoginManager`) with single-instance launch guard and atomic symlink-safe installer (`scripts/install.sh`).
- **35 Swift Testing unit tests** covering history, Retina flattening, CoreText steps/text, Bidi/Zalgo sanitization, offline Vision OCR + redaction enforcement, ancestor-symlink rejection, and exclusive `0600` Quick Save writes.

### Changed
- **Zero-Resource Idle Mode:** `NSPopover`, `CaptureOverlayController`, and `ToastHUDWindow` are created strictly on demand and torn down on close; `AnnotationRenderer.releaseCachedResources()` frees Metal `CIContext` after each export.
- Default redaction style changed to irreversible **Solid (`Sólido`)**.
- Capture overlay automatically dismisses on application focus loss (`didResignActiveNotification`) to prevent blind keystrokes into background apps.
- GitHub Actions CI (`ci.yml`) pins actions to immutable 40-char commit SHAs with `persist-credentials: false` and `timeout-minutes: 20`.

## [1.0.0] - 2026-12-25

### Added
- Native macOS menu bar screenshot utility built with **Swift 6** and zero third-party dependencies (`~1.1 MB` binary, `~2.1 MB` `.app` bundle).
- Instant frozen-screen capture via `ScreenCaptureKit` (`SCScreenshotManager`) excluding Snipr's own UI.
- System-wide global hotkey (`⌘⇧2`) via `Carbon.HIToolbox` with zero Accessibility permission requirement.
- In-place Apple-minimalist selection overlay with 8-handle resizing, live pixel dimensions badge, and smart auto-positioning frosted-glass toolbar.
- Real-time annotation tools: Rectangle (`R`), Geometric Arrow (`A`), Smooth Freehand Pen (`P`), Translucent Highlighter (`H`), and irreversible CoreImage Pixelate / Gaussian Blur (`B`).
- Immutable Undo / Redo stack (`⌘Z` / `⇧⌘Z`).
- Instant flattened Retina clipboard copy (`⌘C` / `Enter`) with dual PNG + TIFF representations and 144 DPI Retina metadata for 1:1 physical paste sizing.
- Multi-format native export (`⌘S`) supporting **PNG, JPEG, HEIC, and TIFF** with configurable lossy compression quality.
- Minimalist Swiss/Apple geometric icon generator (`AppIcon.icns`) and Xcode-free release bundler (`scripts/bundle.sh`).
- Comprehensive **Swift Testing** suite (`20` unit tests covering history, Retina flattening, blur redaction, and multi-format DPI export).
- Portfolio documentation and hands-on `docs/SWIFT_LEARNING_GUIDE.md`.
