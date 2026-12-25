# Contributing to Snipr

Thank you for your interest in contributing to **Snipr**! Whether you are fixing a bug, improving macOS ergonomics, or proposing a new annotation tool, contributions are very welcome.

## Prerequisites

- **macOS 15.0+** (Apple Silicon or Intel)
- **Swift 6.0+** via Xcode Command Line Tools (`xcode-select --install`) — full Xcode is **not** required.

## Development Workflow

```bash
# 1. Clone the repository
git clone https://github.com/matiascastill0/snipr.git
cd snipr

# 2. Run the Swift Testing unit suite
swift test --disable-xctest --enable-swift-testing

# 3. Build and package a signed local Snipr.app
./scripts/bundle.sh

# 4. Launch and test manually
open dist/Snipr.app
```

## Coding Standards

- **Strict Swift 6 Concurrency:** Zero warnings under Swift 6 language mode (`@MainActor` for UI/AppKit/Carbon, `Sendable` value models).
- **Zero External Dependencies:** Keep Snipr lightweight and self-contained using Apple system frameworks only.
- **Test Pure Logic in `SniprCore`:** Any new rendering, geometry, export, or history behavior should live in `Sources/SniprCore` and include Swift Testing coverage in `Tests/SniprTests`.
- **Memory Discipline:** Never retain `CGImage` / `CapturedDisplay` instances after the capture overlay closes.

## Commit & Pull Request Guidelines

- Follow Conventional Commits (`feat:`, `fix:`, `perf:`, `docs:`, `test:`, `refactor:`).
- Keep PRs focused on a single concern and include test verification output.
- Verify both `swift test --disable-xctest --enable-swift-testing` and `./scripts/bundle.sh` pass cleanly before opening a PR.
