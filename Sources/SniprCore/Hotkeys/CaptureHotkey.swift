import AppKit
import Carbon.HIToolbox
import Foundation

/// Persisted global keyboard shortcut for triggering Snipr captures.
///
/// Enforces macOS safety invariants:
/// - Requires at least one primary modifier (`⌘`, `⌃`, or `⌥`) so plain typing keys
///   can never be hijacked system-wide.
/// - Rejects modifier-only keys and critical macOS system shortcuts (`⌘Q`, `⌘Tab`,
///   `⌘Space`, `Esc`) so users can never lock themselves out.
public struct CaptureHotkey: Equatable, Hashable, Sendable, Codable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public static let allowedCarbonModifierMask: UInt32 = UInt32(
        cmdKey | shiftKey | optionKey | controlKey
    )

    public static let primaryCarbonModifierMask: UInt32 = UInt32(
        cmdKey | optionKey | controlKey
    )

    /// Default Snipr capture shortcut: `⌘⇧2`.
    public static let defaultCapture = CaptureHotkey(
        keyCode: UInt32(kVK_ANSI_2),
        carbonModifiers: UInt32(cmdKey | shiftKey)
    )

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & Self.allowedCarbonModifierMask
    }

    /// Creates a `CaptureHotkey` from a live AppKit `.keyDown` event if valid.
    public init?(event: NSEvent) {
        let carbonMods = Self.carbonModifiers(from: event.modifierFlags)
        let candidate = CaptureHotkey(
            keyCode: UInt32(event.keyCode),
            carbonModifiers: carbonMods
        )
        guard candidate.isValid else { return nil }
        self = candidate
    }

    /// Converts AppKit `NSEvent.ModifierFlags` into Carbon modifier flags.
    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.shift)   { result |= UInt32(shiftKey) }
        if flags.contains(.option)  { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    /// Returns `true` when this shortcut is safe and valid for global registration.
    public var isValid: Bool {
        // Must have a known non-modifier key label.
        guard Self.keyLabel(for: keyCode) != nil else { return false }

        // Require at least one primary modifier (⌘, ⌥, or ⌃) unless it is a Function key (F1–F12).
        let isFunctionKey = Self.functionKeyCodes.contains(keyCode)
        if !isFunctionKey && (carbonModifiers & Self.primaryCarbonModifierMask) == 0 {
            return false
        }

        // Never allow binding Escape alone or critical system shortcuts.
        if keyCode == UInt32(kVK_Escape) { return false }

        let modsOnlyCmd = (carbonModifiers == UInt32(cmdKey))
        if modsOnlyCmd {
            switch Int(keyCode) {
            case kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M,
                 kVK_Tab, kVK_Space, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z:
                return false
            default:
                break
            }
        }

        return true
    }

    /// Canonical macOS HIG symbol string (e.g. `⌘⇧2`, `⌃⌥S`, `⌘⌥4`).
    public var displayString: String {
        var prefix = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { prefix += "⌃" }
        if (carbonModifiers & UInt32(optionKey))  != 0 { prefix += "⌥" }
        if (carbonModifiers & UInt32(shiftKey))   != 0 { prefix += "⇧" }
        if (carbonModifiers & UInt32(cmdKey))     != 0 { prefix += "⌘" }
        let key = Self.keyLabel(for: keyCode) ?? "?"
        return prefix + key
    }

    /// Human-friendly symbol string in the familiar `⌘⇧2` order when Command is primary,
    /// or Apple HIG canonical order otherwise.
    public var badgeString: String {
        if carbonModifiers == UInt32(cmdKey | shiftKey), let key = Self.keyLabel(for: keyCode) {
            return "⌘⇧\(key)"
        }
        return displayString
    }

    // MARK: - Virtual Key Mapping

    private static let functionKeyCodes: Set<UInt32> = [
        UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
        UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
        UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12)
    ]

    /// Maps macOS virtual key codes to readable keycaps (returns `nil` for modifier-only keys).
    public static func keyLabel(for keyCode: UInt32) -> String? {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"

        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"

        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"

        case kVK_Space: return "Space"
        case kVK_Tab: return "⇥"
        case kVK_Return: return "↩"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"

        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"

        default:
            return nil
        }
    }
}
