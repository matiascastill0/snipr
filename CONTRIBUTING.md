# Contributing

## Requirements

- macOS 15.0+
- Swift 6.0+ (Xcode Command Line Tools: `xcode-select --install`)

Full Xcode is not required.

## Local workflow

```bash
git clone https://github.com/matiascastill0/snipr.git
cd snipr

# Run all Swift Testing suites
swift test --disable-xctest --enable-swift-testing

# Build and verify release bundle (dist/Snipr.app)
./scripts/bundle.sh
```

## Project invariants

Keep these constraints intact in every pull request:

1. **Zero external dependencies and zero networking.** Stick to Apple system frameworks declared in `Package.swift`.
2. **Zero Swift 6 concurrency warnings.** Keep UI, AppKit, and Carbon isolated to `@MainActor` and value models `Sendable`.
3. **Pure logic belongs in `SniprCore`.** New rendering, geometry, OCR, or export logic must live in `Sources/SniprCore` with unit tests in `Tests/SniprTests`.
4. **Fail-closed redaction and strict memory cleanup.** Never silently skip redaction errors, and never retain full-display `CGImage` references or GPU contexts once the overlay dismisses.
5. **Preserve bundle discipline.** Avoid eager SwiftUI initialization at boot and avoid adding large static assets.

## Commits & PRs

- Use Conventional Commits (`feat:`, `fix:`, `perf:`, `docs:`, `test:`, `refactor:`, `chore:`).
- Keep changes scoped to one problem or feature.
- Confirm both `swift test --disable-xctest --enable-swift-testing` and `./scripts/bundle.sh` pass cleanly before opening a PR.
