# Changelog

All notable changes to **Snipr** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Native macOS Launch at Login via `ServiceManagement.SMAppService.mainApp` (`LaunchAtLoginManager`) with automatic first-run registration when installed in `/Applications` and an explicit toggle in the Menu Bar popover.
- Single-instance launch guard in `SniprMain` to prevent duplicate menu bar processes.
- One-command local installer (`scripts/install.sh`) that builds, installs to `/Applications/Snipr.app`, and launches Snipr.

### Changed
- **Zero-Resource Idle Mode:** `NSPopover`, `CaptureOverlayController`, and `ToastHUDWindow` are now instantiated strictly on demand and torn down immediately on close (zero SwiftUI views in memory at idle).
- `AnnotationRenderer.releaseCachedResources()` releases the Metal `CIContext` right after copy/save finishes, returning GPU memory to macOS between captures.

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
