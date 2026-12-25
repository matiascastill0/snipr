import AppKit

/// Pure SwiftPM-compatible macOS entry point for Snipr.
///
/// Using an explicit `@main` enum avoids SwiftUI `App`/`Scene` lifecycle edge cases
/// when launching as a standalone accessory menu bar app outside Xcode.
@main
enum SniprMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        // Retain the delegate strongly for the lifetime of the run loop,
        // because `NSApplication.delegate` is a weak reference.
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
