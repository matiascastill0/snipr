# Security & Privacy Policy

**Snipr** is designed from first principles to be **100% local, transparent, and auditable**.

## Core Security Guarantees

- **Zero Network Access:** Snipr contains no networking code (`URLSession`, `NWConnection`, sockets, telemetry, crash reporters, or auto-updaters). Your screenshots never leave your Mac.
- **Zero Third-Party Dependencies:** Built exclusively with Apple system frameworks (`ScreenCaptureKit`, `CoreGraphics`, `CoreImage`, `ImageIO`, `Carbon`, `AppKit`, `SwiftUI`). Every line of code is inspectable directly in `Sources/`.
- **Minimal macOS Permissions:**
  - **Screen Recording (Required):** Used solely on demand when you trigger a capture (`⌘⇧2` or Menu Bar button) via `ScreenCaptureKit`.
  - **Accessibility (NOT Required):** Global shortcuts use `Carbon.HIToolbox` (`RegisterEventHotKey`), avoiding invasive keystroke-monitoring permissions.
- **Fail-Closed Redaction & Censorship Guidance:**
  - **Solid Blackout (`Sólido`):** Replaces every pixel in the selected rectangle with an opaque solid fill (non-antialiased integral pixel bounds) — **information-theoretically irreversible**. Always use **Solid** for passwords, API keys, tokens, and regulated PII.
  - **Pixelate / Gaussian Blur (`Pixelado` / `Desenfoque`):** Flattened directly into the exported raster buffer (never stored as a removable layer) for casual visual obfuscation, though academic reconstruction attacks (such as *Depix* or deconvolution) can target blurred/pixelated text.
  - **Fail-Closed:** If a redaction filter ever fails to render, Snipr aborts with `RenderError.redactionFailed` instead of silently exporting unredacted pixels.
- **Memory & Hardened Runtime Hygiene:**
  - Full-display `CGImage` buffers are explicitly released on overlay dismissal (`CaptureOverlayController.dismiss()`).
  - Release bundles built via `scripts/bundle.sh` enable macOS **Hardened Runtime** (`--options runtime`) and strict signature verification (`codesign --verify --deep --strict`).

## Supported Versions

| Version | Supported |
| :--- | :---: |
| `1.0.x` | Yes |

## Reporting a Vulnerability

If you discover a security or privacy issue in Snipr, please **do not** open a public issue with exploit details.

Instead, report it confidentially via **GitHub Private Vulnerability Reporting** under the **Security → Advisories** tab of this repository. You can expect an acknowledgment within 48 hours and a coordinated fix before public disclosure.
