# Security & Privacy Policy

**Snipr** is designed from first principles to be **100% local, transparent, and auditable**.

## Core Security Guarantees

- **Zero Network Access:** Snipr contains no networking code (`URLSession`, `NWConnection`, sockets, telemetry, crash reporters, or auto-updaters). Your screenshots never leave your Mac.
- **Zero Third-Party Dependencies:** Built exclusively with Apple system frameworks (`ScreenCaptureKit`, `CoreGraphics`, `CoreImage`, `ImageIO`, `Carbon`, `AppKit`, `SwiftUI`). Every line of code is inspectable directly in `Sources/`.
- **Minimal macOS Permissions:**
  - **Screen Recording (Required):** Used solely on demand when you trigger a capture (`⌘⇧2` or Menu Bar button) via `ScreenCaptureKit`.
  - **Accessibility (NOT Required):** Global shortcuts use `Carbon.HIToolbox` (`RegisterEventHotKey`), avoiding invasive keystroke-monitoring permissions.
- **Fail-Closed Redaction & OCR Protection:**
  - **Solid Blackout (`Sólido` — Default):** Replaces every pixel in the selected rectangle with an opaque solid fill (non-antialiased integral pixel bounds) — **information-theoretically irreversible**. Always use **Solid** for passwords, API keys, tokens, and regulated PII.
  - **Pixelate / Gaussian Blur (`Pixelado` / `Desenfoque`):** Flattened directly into the exported raster buffer (never stored as a removable layer) for casual visual obfuscation, though academic reconstruction attacks (such as *Depix* or deconvolution) can target blurred/pixelated text.
  - **Fail-Closed:** If a redaction filter ever fails to render, Snipr aborts with `RenderError.redactionFailed` instead of silently exporting unredacted pixels.
  - **Redaction-Aware Offline OCR:** On-device `Vision` OCR runs strictly in memory (zero temp files, zero network) and applies all active redaction annotations *before* text extraction so censored secrets can never leak to the clipboard.
- **Filesystem, Input & Focus Hardening:**
  - **TOCTOU-Safe Quick Save (`⇧⌘S`):** Validates absolute canonical paths against ancestor symlinks and writes via POSIX `open(O_DIRECTORY | O_NOFOLLOW)` + `openat(O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)` — immune to symlink swaps and silent file overwrites.
  - **Unicode & Layout DoS Protection:** Inline text strips C0/C1 controls, Bidi spoofing overrides, and line separators while enforcing strict scalar (`480`) and grapheme (`240`) caps.
  - **Focus-Loss Dismissal:** The `.screenSaver`-level capture overlay automatically dismisses on `NSApplication.didResignActiveNotification`, preventing blind keystrokes into background apps.
- **Memory & Hardened Runtime Hygiene:**
  - Full-display `CGImage` buffers, SwiftUI popover views, and Metal `CIContext` resources are explicitly released when returning to idle.
  - Release bundles built via `scripts/bundle.sh` enable macOS **Hardened Runtime** (`--options runtime`) and strict signature verification (`codesign --verify --deep --strict`), and GitHub Actions CI pins third-party actions to immutable commit SHAs with `persist-credentials: false`.

## Supported Versions

| Version | Supported |
| :--- | :---: |
| `1.1.x` | Yes |
| `1.0.x` | Yes |

## Reporting a Vulnerability

If you discover a security or privacy issue in Snipr, please **do not** open a public issue with exploit details.

Instead, report it confidentially via **GitHub Private Vulnerability Reporting** under the **Security → Advisories** tab of this repository. You can expect an acknowledgment within 48 hours and a coordinated fix before public disclosure.
