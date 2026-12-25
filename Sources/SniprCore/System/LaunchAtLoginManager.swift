import AppKit
import Foundation
import ServiceManagement

/// Represents the native macOS Login Item registration state for Snipr.
public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case unavailable

    public var isEnabled: Bool {
        self == .enabled
    }
}

/// Manages native Launch-at-Login registration via `SMAppService.mainApp`.
public protocol LaunchAtLoginManaging: Sendable {
    func currentStatus() -> LaunchAtLoginStatus
    @discardableResult func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus
    func isInstalledInApplicationsFolder() -> Bool
    @MainActor func openLoginItemsSettings()
}

/// Zero-daemon native Launch-at-Login implementation using macOS `ServiceManagement`.
///
/// Uses `SMAppService.mainApp` so Snipr integrates natively with
/// *System Settings › General › Login Items & Extensions* with zero LaunchAgent plists
/// or background helper processes.
public final class LaunchAtLoginManager: LaunchAtLoginManaging, Sendable {

    public init() {}

    public func currentStatus() -> LaunchAtLoginStatus {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return .unavailable
        }
        return Self.mapStatus(SMAppService.mainApp.status)
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return .unavailable
        }

        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                try SMAppService.mainApp.unregister()
            }
        }

        return Self.mapStatus(SMAppService.mainApp.status)
    }

    public func isInstalledInApplicationsFolder() -> Bool {
        let parentPath = Bundle.main.bundleURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .deletingLastPathComponent()
            .path
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        return parentPath == "/Applications" || parentPath == userApplications
    }

    @MainActor
    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func mapStatus(_ status: SMAppService.Status) -> LaunchAtLoginStatus {
        switch status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered:
            return .notRegistered
        case .notFound:
            return .unavailable
        @unknown default:
            return .unavailable
        }
    }
}
