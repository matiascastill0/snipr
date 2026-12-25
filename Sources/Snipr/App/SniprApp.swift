import AppKit

/// Pure SwiftPM-compatible macOS entry point for Snipr.
///
/// Using an explicit `@main` enum avoids SwiftUI `App`/`Scene` lifecycle edge cases
/// when launching as a standalone accessory menu bar app outside Xcode.
@main
enum SniprMain {
    @MainActor
    static func main() {
        // Single-instance guard: if Snipr is already running in the menu bar, exit
        // immediately so duplicate icons and wasted background RAM can never occur.
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            let existingInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != currentPID }
            if !existingInstances.isEmpty {
                return
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        // Retain the delegate strongly for the lifetime of the run loop,
        // because `NSApplication.delegate` is a weak reference.
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
