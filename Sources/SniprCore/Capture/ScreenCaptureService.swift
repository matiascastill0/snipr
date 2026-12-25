import AppKit
import CoreGraphics
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

/// Captures full-resolution Retina screenshots of the active display using macOS `ScreenCaptureKit`.
public final class ScreenCaptureKitService: ScreenCapturing, Sendable {
    public init() {}

    /// Checks whether the process currently holds Screen Recording permission without prompting.
    public func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Triggers the system Screen Recording permission prompt if not yet granted.
    public func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    /// Captures a frozen, Retina-resolution snapshot of the display currently containing the cursor.
    public func captureActiveDisplay(showsCursor: Bool = false) async throws -> CapturedDisplay {
        let activeScreen = try await resolveActiveScreen()

        let shareableContent: SCShareableContent
        do {
            shareableContent = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            throw mapCaptureError(error)
        }

        guard let matchedDisplay = shareableContent.displays.first(where: {
            $0.displayID == activeScreen.displayID
        }) ?? shareableContent.displays.first else {
            throw ScreenCaptureError.noActiveDisplay
        }

        let resolvedDisplayID = matchedDisplay.displayID
        let resolvedFrame: CGRect
        let requestedScaleFactor: CGFloat

        if matchedDisplay.displayID == activeScreen.displayID {
            resolvedFrame = activeScreen.frame
            requestedScaleFactor = activeScreen.scaleFactor
        } else if let fallbackScreen = await screenMetadata(for: matchedDisplay.displayID) {
            resolvedFrame = fallbackScreen.frame
            requestedScaleFactor = fallbackScreen.scaleFactor
        } else {
            // Convert CoreGraphics top-left display frame to AppKit bottom-left coordinates.
            let primaryHeight = await primaryDisplayHeight()
            resolvedFrame = CGRect(
                x: matchedDisplay.frame.origin.x,
                y: primaryHeight - matchedDisplay.frame.origin.y - matchedDisplay.frame.height,
                width: matchedDisplay.frame.width,
                height: matchedDisplay.frame.height
            )
            requestedScaleFactor = 1.0
        }

        let excludedApplications = ownRunningApplications(in: shareableContent.applications)
        let filter = SCContentFilter(
            display: matchedDisplay,
            excludingApplications: excludedApplications,
            exceptingWindows: []
        )

        let config = SCStreamConfiguration()
        config.width = max(1, Int(round(resolvedFrame.width * requestedScaleFactor)))
        config.height = max(1, Int(round(resolvedFrame.height * requestedScaleFactor)))
        config.showsCursor = showsCursor
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA

        // Preserve native display color gamut (e.g., Display P3) to avoid color shift when freezing.
        if let displaySpaceName = CGDisplayCopyColorSpace(resolvedDisplayID).name {
            config.colorSpaceName = displaySpaceName
        } else {
            config.colorSpaceName = CGColorSpace.sRGB
        }

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            throw mapCaptureError(error)
        }

        // Derive actual scale factor from captured pixels so UI and renderer stay 100% in sync.
        let actualScaleFactor: CGFloat = resolvedFrame.width > 0
            ? max(CGFloat(cgImage.width) / resolvedFrame.width, 1.0)
            : requestedScaleFactor

        return CapturedDisplay(
            image: cgImage,
            displayID: resolvedDisplayID,
            screenFrame: resolvedFrame,
            scaleFactor: actualScaleFactor
        )
    }

    // MARK: - Private Helpers

    private struct ScreenMetadata: Sendable {
        let displayID: CGDirectDisplayID
        let frame: CGRect
        let scaleFactor: CGFloat
    }

    @MainActor
    private func resolveActiveScreen() throws -> ScreenMetadata {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw ScreenCaptureError.noActiveDisplay
        }

        let mouseLocation = NSEvent.mouseLocation
        // Direct hit first, then nearest-screen fallback so cursors parked on
        // maxX/maxY inclusive edges of secondary monitors resolve accurately.
        let screen = screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? screens.min(by: {
                Self.squaredDistance(from: mouseLocation, to: $0.frame)
                    < Self.squaredDistance(from: mouseLocation, to: $1.frame)
            })
            ?? NSScreen.main
            ?? screens.first

        guard let screen else {
            throw ScreenCaptureError.noActiveDisplay
        }

        return Self.metadata(from: screen)
    }

    @MainActor
    private func screenMetadata(for displayID: CGDirectDisplayID) -> ScreenMetadata? {
        guard let screen = NSScreen.screens.first(where: { Self.displayID(for: $0) == displayID }) else {
            return nil
        }
        return Self.metadata(from: screen)
    }

    @MainActor
    private func primaryDisplayHeight() -> CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }

    @MainActor
    private static func metadata(from screen: NSScreen) -> ScreenMetadata {
        ScreenMetadata(
            displayID: displayID(for: screen),
            frame: screen.frame,
            scaleFactor: max(screen.backingScaleFactor, 1.0)
        )
    }

    @MainActor
    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        if let number = screen.deviceDescription[screenNumberKey] as? NSNumber {
            return CGDirectDisplayID(number.uint32Value)
        }
        return CGMainDisplayID()
    }

    private func ownRunningApplications(in applications: [SCRunningApplication]) -> [SCRunningApplication] {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let currentBundleID = Bundle.main.bundleIdentifier

        return applications.filter { application in
            if application.processID == currentPID {
                return true
            }
            if let currentBundleID, !currentBundleID.isEmpty, application.bundleIdentifier == currentBundleID {
                return true
            }
            return false
        }
    }

    private func mapCaptureError(_ error: Error) -> ScreenCaptureError {
        if let captureError = error as? ScreenCaptureError {
            return captureError
        }

        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain,
           nsError.code == SCStreamError.userDeclined.rawValue {
            return .permissionDenied
        }

        if !hasScreenRecordingPermission() {
            return .permissionDenied
        }

        return .captureFailed(error.localizedDescription)
    }
}
