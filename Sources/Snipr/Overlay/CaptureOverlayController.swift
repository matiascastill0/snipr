import AppKit
import SniprCore
import SwiftUI

/// Borderless full-display `NSPanel` that can become key without being pushed
/// below the macOS menu bar or notch.
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // Keep exact 1:1 display coordinates including menu bar and Dock areas.
        frameRect
    }
}

/// Manages the lifecycle, keyboard shortcuts, and memory cleanup of the capture overlay.
///
/// Guarantees that the full-screen `CGImage`, SwiftUI hosting tree, and local event monitor
/// are completely torn down on `dismiss()` so zero screenshot memory remains retained.
@MainActor
final class CaptureOverlayController {
    private var panel: OverlayPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var keyMonitor: Any?

    private var currentDisplay: CapturedDisplay?
    private var session: OverlaySession?

    private var onCopy: ((CapturedDisplay, CGRect, [AnnotationItem]) -> Void)?
    private var onSave: ((CapturedDisplay, CGRect, [AnnotationItem], ExportFormat) -> Void)?
    private var onDismiss: (() -> Void)?

    var isPresented: Bool {
        panel != nil
    }

    func present(
        display: CapturedDisplay,
        preferences: CapturePreferences,
        onCopy: @escaping (CapturedDisplay, CGRect, [AnnotationItem]) -> Void,
        onSave: @escaping (CapturedDisplay, CGRect, [AnnotationItem], ExportFormat) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        dismiss()

        let session = OverlaySession(displaySize: display.logicalSize, preferences: preferences)
        self.currentDisplay = display
        self.session = session
        self.onCopy = onCopy
        self.onSave = onSave
        self.onDismiss = onDismiss

        let overlayPanel = OverlayPanel(
            contentRect: display.screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        overlayPanel.level = .screenSaver
        overlayPanel.isOpaque = false
        overlayPanel.backgroundColor = .clear
        overlayPanel.hasShadow = false
        overlayPanel.ignoresMouseEvents = false
        overlayPanel.acceptsMouseMovedEvents = true
        overlayPanel.hidesOnDeactivate = false
        overlayPanel.isReleasedWhenClosed = false
        overlayPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let rootView = SelectionAndCanvasView(
            display: display,
            session: session,
            onCopy: { [weak self] in self?.triggerCopy() },
            onSave: { [weak self] in self?.triggerSave() },
            onCancel: { [weak self] in self?.dismiss() }
        )

        let hosting = NSHostingView(rootView: AnyView(rootView))
        hosting.frame = NSRect(origin: .zero, size: display.screenFrame.size)
        overlayPanel.contentView = hosting
        overlayPanel.setFrame(display.screenFrame, display: true)

        self.panel = overlayPanel
        self.hostingView = hosting

        installKeyMonitor()

        // Activate so keyboard shortcuts work immediately without clicking inside the overlay.
        NSApplication.shared.activate()
        overlayPanel.makeKeyAndOrderFront(nil)
        overlayPanel.orderFrontRegardless()
        NSCursor.crosshair.set()
    }

    /// Closes the overlay and explicitly releases every reference to the frozen `CGImage`.
    func dismiss() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }

        NSCursor.arrow.set()

        if let hosting = hostingView {
            hosting.rootView = AnyView(EmptyView())
            hostingView = nil
        }

        if let overlayPanel = panel {
            overlayPanel.contentView = nil
            overlayPanel.orderOut(nil)
            overlayPanel.close()
            panel = nil
        }

        let dismissCallback = onDismiss
        currentDisplay = nil
        session = nil
        onCopy = nil
        onSave = nil
        onDismiss = nil
        dismissCallback?()
    }

    // MARK: - Actions

    private func triggerCopy() {
        guard let display = currentDisplay,
              let session = session,
              let copyHandler = onCopy
        else { return }

        if session.draftAnnotation != nil {
            session.commitAnnotation()
        }
        let cropRect = session.exportCropRect
        let annotations = session.history.items
        copyHandler(display, cropRect, annotations)
    }

    private func triggerSave() {
        guard let display = currentDisplay,
              let session = session,
              let saveHandler = onSave
        else { return }

        if session.draftAnnotation != nil {
            session.commitAnnotation()
        }
        let cropRect = session.exportCropRect
        let annotations = session.history.items
        let format = session.selectedExportFormat
        saveHandler(display, cropRect, annotations, format)
    }

    // MARK: - Keyboard Shortcut Monitor

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    /// Returns `true` when the key event was consumed by the overlay.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let session else { return false }

        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])

        // Escape: cancel and release memory immediately.
        if event.keyCode == 53 {
            dismiss()
            return true
        }

        // Return (36) or Numpad Enter (76): copy flattened screenshot & dismiss.
        if (event.keyCode == 36 || event.keyCode == 76) && (modifiers.isEmpty || modifiers == .command) {
            triggerCopy()
            return true
        }

        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Command + Shift + Z: Redo
        if modifiers == [.command, .shift] && key == "z" {
            if !session.isInteracting {
                session.redo()
            }
            return true
        }

        // Command shortcuts
        if modifiers == .command {
            switch key {
            case "c":
                triggerCopy()
                return true
            case "s":
                triggerSave()
                return true
            case "z":
                if !session.isInteracting {
                    session.undo()
                }
                return true
            default:
                return false
            }
        }

        // Single-key tool switches (no modifiers, or Shift for uppercase letters).
        // Ignored while actively dragging so mid-stroke tool changes cannot strand a draft.
        if (modifiers.isEmpty || modifiers == .shift) && !session.isInteracting {
            switch key {
            case "r":
                session.selectTool(.rectangle)
                return true
            case "a":
                session.selectTool(.arrow)
                return true
            case "p":
                session.selectTool(.pen)
                return true
            case "h":
                session.selectTool(.highlighter)
                return true
            case "b":
                session.selectTool(.blur)
                return true
            case "v":
                session.selectTool(.select)
                return true
            default:
                return false
            }
        }

        return false
    }
}
