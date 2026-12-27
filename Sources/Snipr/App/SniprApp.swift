import AppKit
import Foundation
import SniprCore

/// Pure SwiftPM-compatible macOS entry point for Snipr.
///
/// Uses a kernel-atomic POSIX `flock` (`SingleInstanceLock`) so System Settings'
/// "Quit & Reopen" and rapid relaunches never race against a terminating predecessor.
@main
enum SniprMain {
    static let reopenNotificationName = Notification.Name("com.matiascastill0.snipr.reopen")

    @MainActor
    static func main() {
        let isRelaunch = CommandLine.arguments.contains("--relaunch")
        let instanceLock = SingleInstanceLock()
        let retryWindow: TimeInterval = isRelaunch ? 2.5 : 0.6

        if !instanceLock.tryAcquire(retryTimeout: retryWindow) {
            // Another live instance holds the kernel lock: signal it to open its Menu Bar popover.
            DistributedNotificationCenter.default().postNotificationName(
                reopenNotificationName,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            return
        }
        defer { instanceLock.release() }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        // Retain the delegate strongly for the lifetime of the run loop,
        // because `NSApplication.delegate` is a weak reference.
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
