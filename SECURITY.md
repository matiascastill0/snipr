# Security & Privacy Policy

Snipr runs entirely offline with zero external dependencies. Every system framework linked by the app is declared in `Package.swift`:

`Accelerate`, `AppKit`, `Carbon`, `CoreGraphics`, `CoreImage`, `CoreML`, `CoreText`, `ScreenCaptureKit`, `ServiceManagement`, `SwiftUI`, `UniformTypeIdentifiers`, and `Vision`.

## Automated Security Gates

Every CI build and release runs [`scripts/security-check.sh`](scripts/security-check.sh) and the `SecurityAudit` test suite to enforce fail-closed invariants:
- **Zero networking linkage:** verifies via `otool -L` and `nm -u` that `Snipr` links no `CFNetwork`, `Network.framework`, `WebKit`, `libcurl`, or `NSURLSession` symbols.
- **Hardened Runtime & signature:** verifies `codesign --verify --deep --strict` and the `runtime` flag (blocking `DYLD_INSERT_LIBRARIES` injection and unsigned dylib loading).
- **Bundle & plist hygiene:** fails if the bundle contains any symbolic links, setuid/setgid bits, unexpected `CFBundleIdentifier`, or unneeded macOS privacy keys (camera, microphone, location, contacts, AppleEvents).
- **Zero metadata leakage:** unit-tested across PNG, JPEG, HEIC, and TIFF exports to confirm no GPS, EXIF, IPTC, or host-identifying TIFF tags are emitted.

## Guarantees

### Network & telemetry
- No networking APIs (`URLSession`, `Network`, `CFNetwork`, sockets), analytics, crash reporters, or background auto-updaters exist in the binary.
- The only external actions triggered via `NSWorkspace.shared.open` are explicit user clicks:
  1. Opening local macOS System Settings (`x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture`) when Screen Recording permission is missing.
  2. Opening [GitHub Releases](https://github.com/matiascastill0/snipr/releases/latest) in the user's browser only when clicking **Updates** in the Menu Bar popover.

### Permissions
- **Screen Recording (required):** Used only when you trigger a capture.
- **Accessibility (not required):** Global hotkeys use `Carbon.HIToolbox` (`RegisterEventHotKey`), not `CGEventTap`.
- **Login Items (optional):** Launch at Login uses a transparent, user-controlled LaunchAgent plist at `~/Library/LaunchAgents/com.matiascastill0.snipr.plist` (`RunAtLoad = true`, `KeepAlive = false`, `LimitLoadToSessionType = Aqua`, launching `/Applications/Snipr.app/Contents/MacOS/Snipr --background`). Written atomically without following symlinks and deleted cleanly when toggled off in the Menu Bar. No helper daemons or privileged background services exist.

### Redaction & OCR
- **Solid (`Sólido`, default):** Fills integral pixel bounds with an opaque matte color (`setShouldAntialias(false)`). This permanently destroys underlying pixel data and is the only mode recommended for passwords, API keys, tokens, and regulated PII.
- **Pixelate & Gaussian Blur:** Flattened into the raster output rather than stored as removable layers, intended for casual visual obfuscation. Do not rely on pixelation or Gaussian blur for secrets, as reconstruction techniques (e.g., Depix or deconvolution) can recover obscured text.
- **Fail-closed rendering:** If a redaction filter fails to execute, `AnnotationRenderer` throws `RenderError.redactionFailed` instead of silently exporting unredacted pixels.
- **Redaction-aware OCR:** `VisionTextRecognitionService` runs strictly in memory on the cropped image *after* all active redactions have been rendered, so censored secrets cannot be extracted to the clipboard.

### Filesystem, updater, input, and overlay hardening
- **Quick Save (`⇧⌘S`):** Rejects relative paths, `..` traversal, NUL bytes, and symlinks on any ancestor or final path component. Writes walk every directory component from `/` using descriptor-chained `openat(O_RDONLY | O_DIRECTORY | O_NOFOLLOW)`, create files exclusively with `openat(O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)`, and verify via `fstat` (`S_ISREG`, `st_nlink == 1`, `st_uid == geteuid()`).
- **Installer & updater (`scripts/install.sh`, `scripts/update.sh`):** Enforce TLS 1.2+, strict single-line SHA-256 manifest format validation, zero symlinks/setuid bits inside extracted bundles, `CFBundleIdentifier` + `codesign --verify --deep --strict` + Hardened Runtime checks, `0700` same-volume staging, and atomic swap with rollback.
- **Text sanitization:** Strips C0/C1 controls, Unicode Bidi overrides/isolates (`U+202A`–`U+202E`, `U+2066`–`U+2069`, `U+200E`, `U+200F`, `U+061C`), and line/paragraph separators while capping input at 480 Unicode scalars / 240 grapheme clusters. `InlineAnnotationTextField` disables rich text attributes and graphics imports.
- **Shortcut safety (`CaptureHotkey`):** Blocks plain keys without primary modifiers and rejects critical macOS system shortcuts (`⌘Q`, `⌘W`, `⌘Tab`, `⌘Space`, `⌘C/V/X/Z`, `Esc`), with automatic rollback on registration conflicts.
- **Focus-loss dismissal:** The `.screenSaver`-level capture overlay dismisses on `NSApplication.didResignActiveNotification` so keystrokes cannot be typed blindly into background windows.

## Trust Boundaries & Accepted Gaps

In the spirit of transparent threat modeling, the following boundaries are explicitly documented:
- **Ad-hoc signing:** Local builds and CI releases use ad-hoc signing (`codesign --options runtime --sign -`) rather than a paid Apple Developer ID notarized certificate. Rebuilding changes the Mach-O CDHash, requiring macOS Screen Recording re-approval; building locally via `./scripts/install.sh` avoids Gatekeeper quarantine prompts.
- **macOS Clipboard & Universal Clipboard:** Images or OCR text explicitly copied to `NSPasteboard.general` are readable by other apps running under your user session and may sync via Apple Universal Clipboard if Handoff is enabled.
- **User-selected save destinations (`⌘S`):** Interactive `NSSavePanel` writes go to the exact location approved by the user in macOS's standard dialog.
- **Local user session:** Snipr does not defend against malware already executing with your user UID or root privileges on the same Mac.

## Supported Versions

| Version | Supported |
| :--- | :---: |
| `1.2.x` | Yes |
| `< 1.2` | No — please upgrade to the latest release |

## Reporting a Vulnerability

Please do **not** open public issues or pull requests for security vulnerabilities.

Use **GitHub Private Vulnerability Reporting** under the **Security → Advisories → Report a vulnerability** tab of this repository.

Please include:
- Description of the vulnerability and security impact.
- Snipr version / commit SHA and macOS version (`sw_vers`).
- Minimal reproduction steps (with any personal/sensitive data removed).
- Suggested fix, if available.

### Disclosure & Safe Harbor
- We aim to acknowledge reports within 48 hours and coordinate a fix before public disclosure (default **90-day** coordinated disclosure window).
- Good-faith security research conducted on your own machine/installation within this policy is welcomed and supported under Safe Harbor.

### Out of Scope
- Local privilege escalation or attacks requiring pre-existing code execution under the user's UID or root.
- Visual recovery of secrets obscured with `.pixelate` or `.gaussian` blur (documented above; use `.solid` for secrets).
- Missing Apple Developer ID notarization on community ad-hoc builds.
