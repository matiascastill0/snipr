import SniprCore
import Foundation
import Observation

/// Central observable UI state for Snipr.
///
/// Persists `CapturePreferences` automatically to `UserDefaults` whenever any
/// preference property changes.
@MainActor
@Observable
final class SniprState {
    var preferences: CapturePreferences {
        didSet {
            if preferences != oldValue {
                preferences.save()
            }
        }
    }

    var hasScreenPermission: Bool = false
    var launchAtLoginStatus: LaunchAtLoginStatus = .notRegistered
    var isCapturing: Bool = false
    var lastStatusMessage: String?

    init(preferences: CapturePreferences = .load()) {
        self.preferences = preferences
    }
}
