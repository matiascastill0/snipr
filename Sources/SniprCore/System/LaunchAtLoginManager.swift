import AppKit
import Darwin
import Foundation
import ServiceManagement

/// Represents the macOS Launch-at-Login registration state for Snipr.
public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case unavailable

    public var isEnabled: Bool {
        self == .enabled
    }
}

/// Manages Launch-at-Login registration for Snipr.
public protocol LaunchAtLoginManaging: Sendable {
    func currentStatus() -> LaunchAtLoginStatus
    @discardableResult func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus
    func isInstalledInApplicationsFolder() -> Bool
    @MainActor func openLoginItemsSettings()
}

/// Reliable Launch-at-Login manager backed by a transparent, user-controllable
/// `~/Library/LaunchAgents/com.matiascastill0.snipr.plist`.
///
/// Why LaunchAgent instead of `SMAppService.mainApp` alone:
/// On macOS 13+, `SMAppService.mainApp` silently drops or stalls auto-launch after reboots
/// for ad-hoc signed open-source apps (`TeamIdentifier = not set`) whenever the Mach-O CDHash
/// changes. A standard `Aqua` user LaunchAgent with `RunAtLoad = true` and `KeepAlive = false`
/// works 100% reliably across reboots on both Apple Silicon and Intel Macs, stays completely
/// visible in *System Settings › General › Login Items & Extensions*, and is removed cleanly
/// when the user toggles Launch at Login off.
public final class LaunchAtLoginManager: LaunchAtLoginManaging, Sendable {
    public static let agentLabel = "com.matiascastill0.snipr"

    private let launchAgentsDirectoryOverride: URL?
    private let executablePathOverride: String?
    private let bundleURLOverride: URL?

    public init(
        launchAgentsDirectory: URL? = nil,
        executablePath: String? = nil,
        bundleURL: URL? = nil
    ) {
        self.launchAgentsDirectoryOverride = launchAgentsDirectory
        self.executablePathOverride = executablePath
        self.bundleURLOverride = bundleURL
    }

    public var plistURL: URL {
        let dir = launchAgentsDirectoryOverride
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("LaunchAgents", isDirectory: true)
        return dir.appendingPathComponent("\(Self.agentLabel).plist", isDirectory: false)
    }

    private var resolvedBundleURL: URL {
        bundleURLOverride ?? Bundle.main.bundleURL
    }

    private var resolvedExecutablePath: String? {
        if let executablePathOverride { return executablePathOverride }
        return Bundle.main.executableURL?.resolvingSymlinksInPath().standardizedFileURL.path
    }

    public func currentStatus() -> LaunchAtLoginStatus {
        guard resolvedBundleURL.pathExtension == "app" else {
            return .unavailable
        }
        guard let expectedExec = resolvedExecutablePath else {
            return .unavailable
        }

        // Verify the plist exists, is a regular file (not a symlink), and points to this app.
        let path = plistURL.path
        var st = stat()
        guard Darwin.lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              let data = try? Data(contentsOf: plistURL),
              let raw = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = raw["ProgramArguments"] as? [String],
              args.first == expectedExec,
              (raw["RunAtLoad"] as? Bool) == true
        else {
            return .notRegistered
        }

        return .enabled
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        guard resolvedBundleURL.pathExtension == "app",
              let execPath = resolvedExecutablePath,
              execPath.hasPrefix("/")
        else {
            return .unavailable
        }

        // Clean up any stale SMAppService.mainApp registration so macOS never launches twice.
        if bundleURLOverride == nil {
            if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                try? SMAppService.mainApp.unregister()
            }
        }

        let fm = FileManager.default
        let targetURL = plistURL
        let dirURL = targetURL.deletingLastPathComponent()

        if !enabled {
            var st = stat()
            if Darwin.lstat(targetURL.path, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFREG else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try fm.removeItem(at: targetURL)
            }
            return .notRegistered
        }

        // Ensure ~/Library/LaunchAgents exists and is a real directory (not a symlink).
        if !fm.fileExists(atPath: dirURL.path) {
            try fm.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        var dirStat = stat()
        guard Darwin.lstat(dirURL.path, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR
        else {
            throw CocoaError(.fileWriteNoPermission)
        }

        // Refuse to overwrite a symlink at the target plist path.
        var existingStat = stat()
        if Darwin.lstat(targetURL.path, &existingStat) == 0,
           (existingStat.st_mode & S_IFMT) != S_IFREG
        {
            throw CocoaError(.fileWriteNoPermission)
        }

        let plistDict: [String: Any] = [
            "Label": Self.agentLabel,
            "ProgramArguments": [execPath, "--background"],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua"
        ]

        let xmlData = try PropertyListSerialization.data(
            fromPropertyList: plistDict,
            format: .xml,
            options: 0
        )

        // Write atomically via temp file in the same directory with 0644 permissions.
        let tempName = ".\(Self.agentLabel).\(UUID().uuidString).tmp"
        let tempURL = dirURL.appendingPathComponent(tempName, isDirectory: false)
        let fd = Darwin.open(
            tempURL.path,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
            mode_t(0o644)
        )
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        do {
            try xmlData.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var remaining = rawBuffer.count
                var offset = 0
                while remaining > 0 {
                    let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    remaining -= written
                    offset += written
                }
            }
            Darwin.close(fd)
            if Darwin.rename(tempURL.path, targetURL.path) != 0 {
                let code = Int(errno)
                _ = Darwin.unlink(tempURL.path)
                throw NSError(domain: NSPOSIXErrorDomain, code: code)
            }
        } catch {
            Darwin.close(fd)
            _ = Darwin.unlink(tempURL.path)
            throw error
        }

        return currentStatus()
    }

    public func isInstalledInApplicationsFolder() -> Bool {
        let parentPath = resolvedBundleURL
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
}
