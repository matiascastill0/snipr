import AppKit
import Foundation

/// Pure SwiftPM-compatible macOS entry point for Snipr.
///
/// Using an explicit `@main` enum avoids SwiftUI `App`/`Scene` lifecycle edge cases
/// when launching as a standalone accessory menu bar app outside Xcode.
@main
enum SniprMain {
    static let reopenNotificationName = Notification.Name("com.matiascastill0.snipr.reopen")

    @MainActor
    static func main() {
        // Single-instance guard: if Snipr is already running in the menu bar, signal it to
        // open its Menu Bar popover so clicking Snipr in Finder/Spotlight always gives feedback.
        let isRelaunch = CommandLine.arguments.contains("--relaunch")
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            if isRelaunch {
                // Wait briefly for the terminating predecessor to exit cleanly.
                for _ in 0..<25 {
                    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                        .filter { $0.processIdentifier != currentPID }
                    if others.isEmpty { break }
                    Thread.sleep(forTimeInterval: 0.05)
                }
            } else {
                let existingInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .filter { $0.processIdentifier != currentPID }
                if !existingInstances.isEmpty {
                    DistributedNotificationCenter.default().postNotificationName(
                        reopenNotificationName,
                        object: nil,
                        userInfo: nil,
                        deliverImmediately: true
                    )
                    return
                }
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
