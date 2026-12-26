# Security & Privacy Policy

Snipr runs entirely offline with no external dependencies. Every system framework linked by the app is declared in `Package.swift`:

`Accelerate`, `AppKit`, `Carbon`, `CoreGraphics`, `CoreImage`, `CoreML`, `CoreText`, `ScreenCaptureKit`, `ServiceManagement`, `SwiftUI`, `UniformTypeIdentifiers`, and `Vision`.

## Guarantees

### Network & telemetry
- No networking APIs (`URLSession`, `Network`, `CFNetwork`, sockets), analytics, crash reporters, or auto-updaters exist anywhere in the repository.
- The only URL opened by the app is the local macOS Settings deep link (`x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture`) when Screen Recording access is missing.

### Permissions
- **Screen Recording (required):** Used only when you trigger a capture.
- **Accessibility (not required):** Global hotkeys use `Carbon.HIToolbox` (`RegisterEventHotKey`), not `CGEventTap`.
- **Login Items (optional):** Launch at Login uses `ServiceManagement.SMAppService.mainApp` with no hidden LaunchAgents or helper binaries.

### Redaction & OCR
- **Solid (`Sólido`, default):** Fills integral pixel bounds with an opaque matte color (`setShouldAntialias(false)`). This permanently destroys underlying pixel data and is the only mode recommended for passwords, API keys, tokens, and regulated PII.
- **Pixelate & Gaussian Blur:** Flattened into the raster output rather than stored as removable layers, intended for casual visual obfuscation. Do not rely on pixelation or Gaussian blur for secrets, as reconstruction techniques (e.g., Depix or deconvolution) can recover obscured text.
- **Fail-closed rendering:** If a redaction filter fails to execute, `AnnotationRenderer` throws `RenderError.redactionFailed` instead of silently exporting unredacted pixels.
- **Redaction-aware OCR:** `VisionTextRecognitionService` runs strictly in memory on the cropped image *after* all active redactions have been rendered, so censored secrets cannot be extracted to the clipboard. Note that clipboard contents copied to `NSPasteboard.general` may still sync via Apple Universal Clipboard if Handoff is enabled on your Mac.

### Filesystem, input, and overlay hardening
- **Quick Save (`⇧⌘S`):** Rejects relative paths, `..` traversal, NUL bytes, and symlinks on any ancestor or final path component. Writes use POSIX `open(O_RDONLY | O_DIRECTORY | O_NOFOLLOW)` followed by `openat(O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)` to prevent TOCTOU races, symlink swaps, and accidental overwrites.
- **Installer (`scripts/install.sh`):** Rejects symlinked install destinations, stages into a `0700` temp directory on the same volume, and swaps `/Applications/Snipr.app` atomically.
- **Text sanitization:** Strips C0/C1 controls, Unicode Bidi overrides/isolates (`U+202A`–`U+202E`, `U+2066`–`U+2069`, `U+200E`, `U+200F`, `U+061C`), and line/paragraph separators while capping input at 480 Unicode scalars / 240 grapheme clusters to prevent layout DoS.
- **Focus-loss dismissal:** The `.screenSaver`-level capture overlay dismisses on `NSApplication.didResignActiveNotification` so keystrokes cannot be typed blindly into background windows.
- **Code signing & CI:** `scripts/bundle.sh` enables Hardened Runtime (`--options runtime`) and verifies with `codesign --verify --deep --strict`. GitHub Actions runs with `permissions: contents: read`, `persist-credentials: false`, `timeout-minutes: 20`, and SHA-pinned actions.

## Supported versions

| Version | Supported |
| :--- | :---: |
| `1.2.x` | Yes |
| `1.1.x` | Yes |

## Reporting a vulnerability

Please do not disclose security issues in public issues or pull requests. Use **GitHub Private Vulnerability Reporting** under the **Security → Advisories** tab of this repository. Reports are acknowledged within 48 hours and patched before public disclosure.
