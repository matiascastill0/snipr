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
    private var resignActiveObserver: NSObjectProtocol?
    private var armResignObserverTask: Task<Void, Never>?

    private var currentDisplay: CapturedDisplay?
    private var session: OverlaySession?

    private var onCopy: ((CapturedDisplay, CGRect, [AnnotationItem], PresentationStyle) -> Void)?
    private var onSave: ((CapturedDisplay, CGRect, [AnnotationItem], ExportFormat, PresentationStyle) -> Void)?
    private var onQuickSave: ((CapturedDisplay, CGRect, [AnnotationItem], ExportFormat, PresentationStyle) -> Void)?
    private var onOCR: ((CapturedDisplay, CGRect, [AnnotationItem]) -> Void)?
    private var onDismiss: (() -> Void)?

    var isPresented: Bool {
        panel != nil
    }

    func present(
        display: CapturedDisplay,
        preferences: CapturePreferences,
        onCopy: @escaping (CapturedDisplay, CGRect, [AnnotationItem], PresentationStyle) -> Void,
        onSave: @escaping (CapturedDisplay, CGRect, [AnnotationItem], ExportFormat, PresentationStyle) -> Void,
        onQuickSave: @escaping (CapturedDisplay, CGRect, [AnnotationItem], ExportFormat, PresentationStyle) -> Void,
        onOCR: @escaping (CapturedDisplay, CGRect, [AnnotationItem]) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        dismiss()

        let session = OverlaySession(displaySize: display.logicalSize, preferences: preferences)
        self.currentDisplay = display
        self.session = session
        self.onCopy = onCopy
        self.onSave = onSave
        self.onQuickSave = onQuickSave
        self.onOCR = onOCR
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
            onQuickSave: { [weak self] in self?.triggerQuickSave() },
            onOCR: { [weak self] in self?.triggerOCR() },
            onCancel: { [weak self] in self?.dismiss() }
        )

        let hosting = NSHostingView(rootView: AnyView(rootView))
        // Prevent macOS notch/menu-bar safe areas or SwiftUI ideal-size updates
        // from shifting or resizing the 1:1 frozen full-display overlay.
        hosting.safeAreaRegions = []
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: display.screenFrame.size)
        overlayPanel.contentView = hosting
        overlayPanel.setFrame(display.screenFrame, display: true)

        self.panel = overlayPanel
        self.hostingView = hosting

        installKeyMonitor()

        // Force-activate this `.accessory` app above foreground apps so keyboard shortcuts
        // work immediately, then arm the resign-active dismissal observer after activation settles.
        NSApp.activate(ignoringOtherApps: true)
        overlayPanel.makeKeyAndOrderFront(nil)
        overlayPanel.orderFrontRegardless()
        NSCursor.crosshair.set()

        armResignObserverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, self.panel === overlayPanel else { return }
            self.installResignActiveObserver()
        }
    }

    /// Closes the overlay and explicitly releases every reference to the frozen `CGImage`.
    func dismiss() {
        armResignObserverTask?.cancel()
        armResignObserverTask = nil
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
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
        onQuickSave = nil
        onOCR = nil
        onDismiss = nil
        dismissCallback?()
    }

    // MARK: - Actions

    private func commitPendingEdits(in session: OverlaySession) {
        if session.isEditingText {
            session.commitTextEdit()
        }
        if session.editingAnnotation != nil {
            session.finishMoveAnnotation()
        }
        if session.draftAnnotation != nil {
            session.commitAnnotation()
        }
    }

    private func triggerCopy() {
        guard let display = currentDisplay,
              let session = session,
              let copyHandler = onCopy
        else { return }

        commitPendingEdits(in: session)
        let cropRect = session.exportCropRect
        let annotations = session.history.items
        copyHandler(display, cropRect, annotations, session.presentationStyle)
    }

    private func triggerSave() {
        guard let display = currentDisplay,
              let session = session,
              let saveHandler = onSave
        else { return }

        commitPendingEdits(in: session)
        let cropRect = session.exportCropRect
        let annotations = session.history.items
        let format = session.selectedExportFormat
        saveHandler(display, cropRect, annotations, format, session.presentationStyle)
    }

    private func triggerQuickSave() {
        guard let display = currentDisplay,
              let session = session,
              let quickSaveHandler = onQuickSave
        else { return }

        commitPendingEdits(in: session)
        let cropRect = session.exportCropRect
        let annotations = session.history.items
        let format = session.selectedExportFormat
        quickSaveHandler(display, cropRect, annotations, format, session.presentationStyle)
    }

    private func triggerOCR() {
        guard let display = currentDisplay,
              let session = session,
              let ocrHandler = onOCR
        else { return }

        commitPendingEdits(in: session)
        let cropRect = session.exportCropRect
        // Pass every redaction annotation (.blur / .solid) so OCR NEVER extracts
        // passwords, API keys, or PII that the user has redacted on screen.
        let redactions = session.history.items.filter { item in
            if case .blur = item.kind { return true }
            return false
        }
        ocrHandler(display, cropRect, redactions)
    }

    // MARK: - Keyboard Shortcut & Focus Security Monitors

    private func installResignActiveObserver() {
        // Dismiss cleanly if another app steals focus (e.g. Cmd+Tab) so keystrokes can
        // never be typed blindly into hidden apps behind the .screenSaver overlay.
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss()
            }
        }
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    /// Returns `true` when the key event was consumed by the overlay.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let session else { return false }

        // While the inline text editor is active, respect active IME composition first,
        // and only intercept Escape (cancel) and Return/Enter (commit).
        if session.isEditingText {
            if let textView = panel?.firstResponder as? NSTextView, textView.hasMarkedText() {
                return false
            }
            if event.keyCode == 53 {
                session.cancelTextEdit()
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                session.commitTextEdit()
                return true
            }
            return false
        }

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

        // Backspace (51) or Forward Delete (117): delete selected annotation when not editing text.
        if (event.keyCode == 51 || event.keyCode == 117) && modifiers.isEmpty && !session.isInteracting {
            if session.deleteSelectedAnnotation() {
                return true
            }
        }

        // Arrow keys (123=left, 124=right, 125=down, 126=up): nudge selected annotation by 1pt (10pt with Shift).
        if (modifiers.isEmpty || modifiers == .shift) && !session.isInteracting && session.selectedAnnotationID != nil {
            let step: CGFloat = modifiers == .shift ? 10.0 : 1.0
            switch event.keyCode {
            case 123:
                return session.nudgeSelectedAnnotation(dx: -step, dy: 0)
            case 124:
                return session.nudgeSelectedAnnotation(dx: step, dy: 0)
            case 125:
                return session.nudgeSelectedAnnotation(dx: 0, dy: step)
            case 126:
                return session.nudgeSelectedAnnotation(dx: 0, dy: -step)
            default:
                break
            }
        }

        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Command + Shift shortcuts
        if modifiers == [.command, .shift] {
            switch key {
            case "z":
                if !session.isInteracting {
                    session.redo()
                }
                return true
            case "s":
                triggerQuickSave()
                return true
            default:
                return false
            }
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

        // Single-key tool switches & actions (no modifiers, or Shift for uppercase letters).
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
            case "n":
                session.selectTool(.step)
                return true
            case "t":
                session.selectTool(.text)
                return true
            case "b":
                session.selectTool(.blur)
                return true
            case "v":
                session.selectTool(.select)
                return true
            case "m":
                session.cyclePresentationStyle()
                return true
            case "o":
                triggerOCR()
                return true
            default:
                return false
            }
        }

        return false
    }
}
