import Carbon.HIToolbox
import Foundation
import Testing
@testable import SniprCore

@Suite("CaptureHotkey")
struct CaptureHotkeyTests {

    @Test("Default capture hotkey is Cmd+Shift+2 and valid")
    func defaultCaptureHotkeyIsCmdShift2() {
        let hotkey = CaptureHotkey.defaultCapture
        #expect(hotkey.isValid)
        #expect(hotkey.keyCode == UInt32(kVK_ANSI_2))
        #expect(hotkey.carbonModifiers == UInt32(cmdKey | shiftKey))
        #expect(hotkey.badgeString == "⌘⇧2")
        #expect(hotkey.displayString == "⇧⌘2")
    }

    @Test("Validation rejects unsafe, modifier-only, and plain-letter shortcuts")
    func validationRejectsUnsafeShortcuts() {
        // Plain letter without primary modifier must be rejected.
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: 0).isValid)
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(shiftKey)).isValid)

        // Critical macOS system shortcuts must be rejected so users never lock themselves out.
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_Escape), carbonModifiers: UInt32(cmdKey)).isValid)
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_ANSI_Q), carbonModifiers: UInt32(cmdKey)).isValid)
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_ANSI_W), carbonModifiers: UInt32(cmdKey)).isValid)
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_Tab), carbonModifiers: UInt32(cmdKey)).isValid)
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(cmdKey)).isValid)
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(cmdKey)).isValid)

        // Unknown / modifier-only keyCode must be rejected.
        #expect(!CaptureHotkey(keyCode: UInt32(kVK_Command), carbonModifiers: UInt32(cmdKey)).isValid)
        #expect(!CaptureHotkey(keyCode: 9999, carbonModifiers: UInt32(cmdKey | shiftKey)).isValid)
    }

    @Test("Validation accepts custom combos and Function keys, masking extra flags")
    func validationAcceptsSafeCustomShortcuts() {
        let optCmdS = CaptureHotkey(
            keyCode: UInt32(kVK_ANSI_S),
            carbonModifiers: UInt32(optionKey | cmdKey | alphaLock)
        )
        #expect(optCmdS.isValid)
        #expect(optCmdS.carbonModifiers == UInt32(optionKey | cmdKey))
        #expect(optCmdS.displayString == "⌥⌘S")

        let ctrlShift4 = CaptureHotkey(
            keyCode: UInt32(kVK_ANSI_4),
            carbonModifiers: UInt32(controlKey | shiftKey)
        )
        #expect(ctrlShift4.isValid)
        #expect(ctrlShift4.displayString == "⌃⇧4")

        // Standalone Function keys (e.g., F6) are valid capture triggers.
        let f6 = CaptureHotkey(keyCode: UInt32(kVK_F6), carbonModifiers: 0)
        #expect(f6.isValid)
        #expect(f6.displayString == "F6")
    }

    @Test("CapturePreferences persists custom hotkey and recovers from corrupted defaults")
    func preferencesPersistsCustomHotkeyAndRecoversFromCorruption() throws {
        let suiteName = "SniprHotkeyPrefs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let custom = CaptureHotkey(
            keyCode: UInt32(kVK_ANSI_5),
            carbonModifiers: UInt32(controlKey | optionKey)
        )
        let saved = CapturePreferences(captureHotkey: custom)
        saved.save(to: defaults)

        let reloaded = CapturePreferences.load(from: defaults)
        #expect(reloaded.captureHotkey == custom)

        // Injecting an unsafe shortcut (Cmd+Q) or negative keyCode into defaults falls back cleanly.
        defaults.set(Int(kVK_ANSI_Q), forKey: "Snipr.captureHotkeyKeyCode")
        defaults.set(Int(cmdKey), forKey: "Snipr.captureHotkeyModifiers")
        #expect(CapturePreferences.load(from: defaults).captureHotkey == .defaultCapture)

        defaults.set(-42, forKey: "Snipr.captureHotkeyKeyCode")
        #expect(CapturePreferences.load(from: defaults).captureHotkey == .defaultCapture)
    }

    @Test("GlobalHotkeyManager registers, switches, and unregisters shortcuts safely on MainActor")
    @MainActor
    func globalHotkeyManagerRegistersAndSwitchesCleanly() {
        let manager = GlobalHotkeyManager()
        let first = CaptureHotkey(
            keyCode: UInt32(kVK_F11),
            carbonModifiers: UInt32(controlKey | optionKey | shiftKey)
        )
        let second = CaptureHotkey(
            keyCode: UInt32(kVK_F12),
            carbonModifiers: UInt32(controlKey | optionKey | shiftKey)
        )

        let registeredFirst = manager.register(hotkey: first, handler: {})
        #expect(registeredFirst)
        let registeredSecond = manager.register(hotkey: second, handler: {})
        #expect(registeredSecond)
        // Invalid shortcut must be rejected without crashing.
        let registeredInvalid = manager.register(
            hotkey: CaptureHotkey(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: 0),
            handler: {}
        )
        #expect(!registeredInvalid)

        manager.unregister()
        manager.unregister() // idempotent
    }
}
