import Carbon.HIToolbox
import Foundation

/// Manages a system-wide Carbon global hotkey (`Cmd + Shift + 2` by default) for instant captures.
///
/// Security & lifetime design:
/// - Isolated to `@MainActor` because Carbon HIToolbox event registration and delivery
///   execute strictly on the application's main run loop.
/// - Never passes a raw `Unmanaged` pointer to `self` through Carbon `userData`. Instead,
///   each registration gets a unique `UInt32` ID stored in a `@MainActor` weak-box table,
///   eliminating any possibility of Use-After-Free even if deallocated off the main thread.
@MainActor
public final class GlobalHotkeyManager {
    /// Four-character signature `'SNPR'` identifying Snipr's Carbon hotkeys.
    private static let hotKeySignature: OSType = 0x534E_5052
    private static var nextHotKeyID: UInt32 = 1
    private static var registry: [UInt32: WeakBox] = [:]

    private final class WeakBox {
        weak var manager: GlobalHotkeyManager?
        init(_ manager: GlobalHotkeyManager) {
            self.manager = manager
        }
    }

    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private nonisolated(unsafe) var registeredID: UInt32?
    private var handler: (@MainActor () -> Void)?

    public init() {}

    private struct CarbonCleanupBox: @unchecked Sendable {
        let hotKeyRef: EventHotKeyRef?
        let eventHandlerRef: EventHandlerRef?
        let id: UInt32?
    }

    deinit {
        let box = CarbonCleanupBox(
            hotKeyRef: hotKeyRef,
            eventHandlerRef: eventHandlerRef,
            id: registeredID
        )

        guard box.hotKeyRef != nil || box.eventHandlerRef != nil || box.id != nil else {
            return
        }

        let cleanup: @Sendable () -> Void = {
            if let existingHotKeyRef = box.hotKeyRef {
                UnregisterEventHotKey(existingHotKeyRef)
            }
            if let existingEventHandlerRef = box.eventHandlerRef {
                RemoveEventHandler(existingEventHandlerRef)
            }
            if let existingID = box.id {
                MainActor.assumeIsolated {
                    _ = GlobalHotkeyManager.registry.removeValue(forKey: existingID)
                }
            }
        }

        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }

    /// Registers the default Snipr capture shortcut: `Cmd + Shift + 2`.
    /// - Parameter handler: Invoked on `@MainActor` whenever the global hotkey is pressed.
    /// - Returns: `true` if the hotkey was successfully registered with macOS.
    @discardableResult
    public func registerDefaultCaptureHotkey(handler: @escaping @MainActor () -> Void) -> Bool {
        register(hotkey: .defaultCapture, handler: handler)
    }

    /// Registers a validated `CaptureHotkey` with macOS, replacing any previously registered hotkey.
    @discardableResult
    public func register(
        hotkey: CaptureHotkey,
        handler: @escaping @MainActor () -> Void
    ) -> Bool {
        guard hotkey.isValid else { return false }
        return registerHotkey(
            keyCode: hotkey.keyCode,
            modifiers: hotkey.carbonModifiers,
            handler: handler
        )
    }

    /// Registers a custom Carbon global hotkey, replacing any previously registered hotkey.
    @discardableResult
    public func registerHotkey(
        keyCode: UInt32,
        modifiers: UInt32,
        handler: @escaping @MainActor () -> Void
    ) -> Bool {
        unregister()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var newEventHandlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonEventCallback,
            1,
            &eventType,
            nil,
            &newEventHandlerRef
        )

        guard installStatus == noErr, let installedHandlerRef = newEventHandlerRef else {
            return false
        }

        let assignedID = Self.allocateID()
        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: assignedID
        )

        var newHotKeyRef: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newHotKeyRef
        )

        guard registerStatus == noErr, let registeredHotKeyRef = newHotKeyRef else {
            RemoveEventHandler(installedHandlerRef)
            return false
        }

        self.eventHandlerRef = installedHandlerRef
        self.hotKeyRef = registeredHotKeyRef
        self.registeredID = assignedID
        self.handler = handler
        Self.registry[assignedID] = WeakBox(self)

        return true
    }

    /// Unregisters the active hotkey and removes the Carbon event handler cleanly.
    public func unregister() {
        let existingHotKeyRef = hotKeyRef
        let existingEventHandlerRef = eventHandlerRef
        let existingID = registeredID
        hotKeyRef = nil
        eventHandlerRef = nil
        registeredID = nil
        handler = nil

        if let existingID {
            Self.registry.removeValue(forKey: existingID)
        }
        if let existingHotKeyRef {
            UnregisterEventHotKey(existingHotKeyRef)
        }
        if let existingEventHandlerRef {
            RemoveEventHandler(existingEventHandlerRef)
        }
    }

    // MARK: - Carbon Callback

    private static func allocateID() -> UInt32 {
        var candidate = nextHotKeyID
        while registry[candidate] != nil || candidate == 0 {
            candidate &+= 1
        }
        nextHotKeyID = candidate &+ 1
        return candidate
    }

    private static let carbonEventCallback: EventHandlerUPP = { _, event, _ in
        guard let event else {
            return OSStatus(eventNotHandledErr)
        }

        var incomingHotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &incomingHotKeyID
        )
        guard status == noErr, incomingHotKeyID.signature == GlobalHotkeyManager.hotKeySignature else {
            return OSStatus(eventNotHandledErr)
        }

        let id = incomingHotKeyID.id
        return MainActor.assumeIsolated {
            guard let box = GlobalHotkeyManager.registry[id], let manager = box.manager else {
                GlobalHotkeyManager.registry.removeValue(forKey: id)
                return OSStatus(eventNotHandledErr)
            }
            return manager.dispatchHotKey(id: id)
        }
    }

    private func dispatchHotKey(id: UInt32) -> OSStatus {
        guard registeredID == id, let callback = handler else {
            return OSStatus(eventNotHandledErr)
        }
        callback()
        return noErr
    }
}
