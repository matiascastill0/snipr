<p align="center">
  <img src="assets/snipr-mark.svg" alt="Snipr" width="84" height="84" />
</p>

<h1 align="center">Snipr</h1>

<p align="center">
  A sub-1 MB native macOS screenshot, annotation, and offline OCR utility written in Swift 6.
</p>

<p align="center">
  <a href="https://github.com/matiascastill0/snipr/actions/workflows/ci.yml">
    <img src="https://github.com/matiascastill0/snipr/actions/workflows/ci.yml/badge.svg" alt="CI" />
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License" />
  </a>
  <img src="https://img.shields.io/badge/Swift-6.0-F05138.svg" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/macOS-15%2B-141416.svg" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/bundle-<1%20MB-34C759.svg" alt="Sub-1 MB bundle" />
</p>

---

macOS's built-in `⌘⇧4` workflow waits for a corner thumbnail before letting you annotate, and pressing `⌘C` inside Markup drops the annotations. Snipr replaces that loop with a single frozen-screen overlay: drag, annotate in place, press `⌘C` or `Enter`, and paste the flattened Retina image immediately.

No third-party dependencies, no networking, no Electron, and no Xcode project required to build.

## Measured footprint

Measured on Apple Silicon (`arm64`, macOS 15+ SDK, Swift 6.0.3):

| Metric | Value |
| :--- | :--- |
| Full `.app` bundle (`Snipr.app`, native `arm64`) | **~900 KB** (stripped binary + 10-size Retina `.icns`) |
| Universal release (`--universal`) | **`arm64` + `x86_64`** (Apple Silicon & Intel Macs) |
| External dependencies | **0** (Apple system frameworks only) |
| Idle CPU | **0.0%** (passive Carbon hotkey + `NSStatusItem`, zero timers) |
| Network permissions / calls | **None** |
| Unit tests (`swift test`) | **69 tests** across 10 suites passing in ~0.8 s |

## Features

- **In-place capture & editing:** freezes the active display via `ScreenCaptureKit` (preserving Display P3) with 8 resize handles and live pixel dimensions.
- **Interactive annotations:** rectangles (`R`), geometric arrows (`A`), freehand pen (`P`) and highlighter (`H`) simplified with iterative Ramer–Douglas–Peucker, auto-numbered step badges (`N`), native AppKit inline text (`T`), and fail-closed redaction (`B`). Select, move, resize corners/endpoints, double-click text to edit, nudge with arrow keys, recolor, or delete (`⌫`) any annotation with `V` — all undoable (`⌘Z` / `⇧⌘Z`).
- **Curved borders & presentation frames (`M`):** defaults to `Marco` (a tight 16 pt opaque dark-graphite frame with 12 pt curved corners and soft shadow — zero white-corner artifacts when pasted into WhatsApp, Teams, or JPEG apps), plus `Grafito`, `Claro`, `Océano`, transparent `Curvo PNG`, and `Clásico`.
- **Customizable global shortcut:** defaults to `⌘⇧2` and can be changed directly from the Menu Bar popover (*Preferencias → Atajo de captura*) with conflict rollback and one-click reset.
- **Offline OCR (`O`):** runs Apple `Vision` in memory on the cropped selection after applying any active redactions, copying extracted text to the clipboard.
- **Fast clipboard & disk export:** writes PNG with 144 DPI Retina metadata and serves LZW-compressed TIFF lazily on demand (`NSPasteboardItemDataProvider`). Saves to PNG, JPEG, HEIC, or TIFF (`⌘S`), or writes directly to the last folder with `⇧⌘S` using exclusive POSIX file creation (`0600`).
- **Always-on, low-overhead idle:** registers a clean user LaunchAgent (`~/Library/LaunchAgents/com.matiascastill0.snipr.plist`, `KeepAlive = false`) so ad-hoc and release builds auto-start reliably across reboots, tears down popovers and overlays on close, and drops the Metal `CIContext` after each export.

## Install

Requires **macOS 15.0+** and Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not needed.

```bash
git clone https://github.com/matiascastill0/snipr.git
cd snipr
./scripts/install.sh
```

This builds the release binary (`-Osize -dead_strip`), packages and signs `Snipr.app` with Hardened Runtime, installs it atomically to `/Applications/Snipr.app`, and launches it.

To build locally without installing to `/Applications`:

```bash
./scripts/bundle.sh && open dist/Snipr.app
# Or build a Universal binary (Apple Silicon + Intel):
./scripts/bundle.sh --universal
```

### Updating

Snipr never phones home or runs background updaters. To update cleanly:

- Click **Updates** in the Menu Bar popover to open [GitHub Releases](https://github.com/matiascastill0/snipr/releases/latest), or
- Run `./scripts/update.sh` (pulls `main` fast-forward and reinstalls atomically, or use `./scripts/update.sh --release` to download and SHA-256-verify the latest Universal release archive).

On the first capture, grant **Screen Recording** access in *System Settings → Privacy & Security → Screen & System Audio Recording* and click **Restart Snipr**. Accessibility permission is not required.

> Local builds and CI artifacts use ad-hoc signing (`codesign --options runtime --sign -`) rather than a notarized Apple Developer ID certificate. Building locally with `./scripts/install.sh` avoids Gatekeeper quarantine prompts.

## Keyboard shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘ ⇧ 2` | Capture active display (customizable in Menu Bar preferences) |
| `V` | Select, move, resize, edit text (double-click), nudge (arrows), or delete (`⌫`) |
| `R` / `A` / `P` / `H` | Rectangle / Arrow / Pen / Highlighter |
| `N` / `T` | Numbered step (`1, 2, 3`) / Inline text |
| `B` | Redact (Solid default, Pixelate, or Gaussian blur) |
| `M` | Cycle frame style (Marco, Grafito, Claro, Océano, Curvo PNG, Clásico) |
| `O` | Extract text via offline OCR |
| `⌘ Z` / `⇧ ⌘ Z` | Undo / Redo |
| `⌘ C` or `Enter` | Flatten, copy to clipboard, and close |
| `⌘ S` / `⇧ ⌘ S` | Save with dialog / Quick Save to last folder |
| `Esc` | Cancel text input or dismiss overlay |

## Testing

```bash
swift test --disable-xctest --enable-swift-testing
```

## Documentation

- [Architecture & Performance Notes](docs/ARCHITECTURE.md) — module boundaries, coordinate transforms, single-pass rendering, ROI blur, and memory lifecycle.
- [Security & Privacy Model](SECURITY.md) — threat model, redaction guarantees, filesystem hardening, and vulnerability reporting.
- [Contributing](CONTRIBUTING.md) — coding conventions and PR workflow.
- [Changelog](CHANGELOG.md) — release history.
- [Guía de Swift 6 con Snipr (ES)](docs/SWIFT_LEARNING_GUIDE.md) — hands-on walkthrough of the codebase for learning Swift 6.

## License

[MIT](LICENSE)
