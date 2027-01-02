import AppKit
import os
import SniprCore
import SwiftUI

/// Central macOS application delegate engineered for zero-resource idle operation:
///
/// - When idle, Snipr keeps ONLY a lightweight `NSStatusItem` and one Carbon `EventHotKeyRef`
///   waiting passively on the kernel run loop (0% CPU, zero SwiftUI views, zero GPU `CIContext`,
///   and zero retained `CGImage` buffers).
/// - `NSPopover`, `CaptureOverlayController`, and `ToastHUDWindow` are created lazily on demand
///   and torn down immediately once closed.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let initialAutoLaunchFlagKey = "Snipr.didConfigureInitialLaunchAtLogin"
    private static let launchAtLoginWantedKey = "Snipr.launchAtLoginWanted"
    private static let logger = Logger(subsystem: "com.matiascastill0.snipr", category: "lifecycle")

    let state = SniprState()

    private let captureService = ScreenCaptureKitService()
    private let renderer = AnnotationRenderer()
    private let exporter = ImageExporter()
    private let ocrService = VisionTextRecognitionService()
    private let hotkeyManager = GlobalHotkeyManager()
    private let launchAtLoginManager = LaunchAtLoginManager()

    // Allocated strictly on demand and torn down immediately when idle.
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var fallbackWindow: NSPanel?
    private var fallbackWindowCloseObserver: NSObjectProtocol?
    private var overlayController: CaptureOverlayController?
    private var toastHUD: ToastHUDWindow?
    private var reopenObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var screenParamsObserver: NSObjectProtocol?
    private var isPresentingSavePanel = false
    private var isRecordingHotkey = false

    private static let releasesURL = URL(string: "https://github.com/matiascastill0/snipr/releases/latest")!

    // MARK: - NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.hasScreenPermission = captureService.hasScreenRecordingPermission()
        configureInitialLaunchAtLoginIfNeeded()
        setupStatusItem()
        registerGlobalHotkey()
        installReopenObserver()
        installSystemLifecycleObservers()
        Self.logger.info("Snipr launched cleanly")

        // Open the UI immediately on interactive launch (Spotlight / Applications / Finder)
        // so double-clicking Snipr always gives unmistakable visual confirmation — even on
        // notched MacBooks where menu bar icons may be clipped. Stay quiet when launched by
        // macOS at login (`--background`) or during an internal `--relaunch`.
        let isBackground = CommandLine.arguments.contains("--background")
        let isRelaunch = CommandLine.arguments.contains("--relaunch")
        if !isBackground && !isRelaunch {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                self?.showPopover()
            }
        } else if isRelaunch {
            showToast(
                message: "Snipr listo · \(state.preferences.captureHotkey.badgeString)",
                symbol: "camera.viewfinder",
                onScreenFrame: NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            )
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let observer = reopenObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            reopenObserver = nil
        }
        if let observer = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            sleepObserver = nil
        }
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
        if let observer = screenParamsObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParamsObserver = nil
        }
        teardownOverlay()
        teardownPopover()
        toastHUD?.hideImmediately()
        toastHUD = nil
        renderer.releaseCachedResources()
        hotkeyManager.unregister()
    }

    private func installReopenObserver() {
        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: SniprMain.reopenNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.showPopover()
            }
        }
    }

    /// Keeps Snipr resilient across laptop lid sleep/wake and external monitor hot-plugging:
    /// - Dismisses any open overlay on sleep or display topology changes so a stale `.screenSaver`
    ///   window can never linger misaligned across monitors.
    /// - Re-verifies the global Carbon hotkey on wake from sleep.
    private func installSystemLifecycleObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                Self.logger.info("System sleeping; releasing transient overlay and GPU caches")
                self.teardownOverlay()
                self.closePopover()
                self.renderer.releaseCachedResources()
            }
        }

        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isRecordingHotkey else { return }
                Self.logger.info("System woke; refreshing global capture hotkey")
                self.registerGlobalHotkey()
            }
        }

        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.overlayController?.isPresented == true else { return }
                Self.logger.info("Display parameters changed during capture; dismissing stale overlay")
                self.teardownOverlay()
            }
        }
    }

    // MARK: - Always-On Launch at Login

    /// Ensures `~/Library/LaunchAgents/com.matiascastill0.snipr.plist` is registered when
    /// installed in `/Applications` and the user has Launch at Login enabled (default: on).
    /// Automatically repairs the plist if the app path changed or after an upgrade.
    private func configureInitialLaunchAtLoginIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.launchAtLoginWantedKey) == nil {
            defaults.set(true, forKey: Self.launchAtLoginWantedKey)
        }
        defaults.set(true, forKey: Self.initialAutoLaunchFlagKey)

        let wanted = defaults.bool(forKey: Self.launchAtLoginWantedKey)
        let current = launchAtLoginManager.currentStatus()
        if wanted,
           current != .enabled,
           launchAtLoginManager.isInstalledInApplicationsFolder(),
           let updated = try? launchAtLoginManager.setEnabled(true)
        {
            state.launchAtLoginStatus = updated
            return
        }
        state.launchAtLoginStatus = current
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: Self.initialAutoLaunchFlagKey)
        defaults.set(enabled, forKey: Self.launchAtLoginWantedKey)
        do {
            state.launchAtLoginStatus = try launchAtLoginManager.setEnabled(enabled)
            state.lastStatusMessage = enabled ? "Inicio automático activado" : "Inicio automático desactivado"
        } catch {
            state.launchAtLoginStatus = launchAtLoginManager.currentStatus()
            state.lastStatusMessage = "No se pudo actualizar inicio automático"
        }
    }

    func openLoginItemsSettings() {
        closePopover()
        launchAtLoginManager.openLoginItemsSettings()
    }

    // MARK: - Lazy Menu Bar Setup (Zero Idle SwiftUI Views)

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let icon = NSImage(
                systemSymbolName: "camera.viewfinder",
                accessibilityDescription: "Snipr"
            )?.withSymbolConfiguration(symbolConfig)
            icon?.isTemplate = true

            button.image = icon
            button.toolTip = "Snipr · Captura de pantalla (\(state.preferences.captureHotkey.badgeString))"
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item
    }

    private func registerGlobalHotkey() {
        let hotkey = state.preferences.captureHotkey
        let registered = hotkeyManager.register(hotkey: hotkey) { [weak self] in
            self?.startCapture()
        }
        statusItem?.button?.toolTip = "Snipr · Captura de pantalla (\(hotkey.badgeString))"
        if !registered {
            Self.logger.warning("Global hotkey registration failed")
            state.lastStatusMessage = "Atajo \(hotkey.badgeString) en uso por otra app"
        }
    }

    func setHotkeyRecordingActive(_ recording: Bool) {
        isRecordingHotkey = recording
        if recording {
            hotkeyManager.unregister()
        } else {
            registerGlobalHotkey()
        }
    }

    @discardableResult
    func updateCaptureHotkey(_ newHotkey: CaptureHotkey) -> Bool {
        guard newHotkey.isValid else {
            state.lastStatusMessage = "Usa ⌘, ⌥ o ⌃ + una tecla válida"
            return false
        }

        let previous = state.preferences.captureHotkey
        isRecordingHotkey = false
        let registered = hotkeyManager.register(hotkey: newHotkey) { [weak self] in
            self?.startCapture()
        }

        if registered {
            state.preferences.captureHotkey = newHotkey
            statusItem?.button?.toolTip = "Snipr · Captura de pantalla (\(newHotkey.badgeString))"
            state.lastStatusMessage = "Atajo actualizado · \(newHotkey.badgeString)"
            return true
        }

        // Roll back cleanly so the user is never left without a working shortcut.
        _ = hotkeyManager.register(hotkey: previous) { [weak self] in
            self?.startCapture()
        }
        state.lastStatusMessage = "Atajo \(newHotkey.badgeString) en uso por otra app"
        return false
    }

    func openReleasesPage() {
        closePopover()
        NSWorkspace.shared.open(Self.releasesURL)
    }

    @objc
    private func togglePopover(_ sender: AnyObject?) {
        if let existing = popover, existing.isShown {
            existing.performClose(sender)
            return
        }
        if fallbackWindow != nil {
            closePopover()
            return
        }
        showPopover()
    }

    private func makeMenuBarView() -> MenuBarView {
        MenuBarView(
            state: state,
            onStartCapture: { [weak self] in
                self?.startCapture()
            },
            onOpenPermissions: { [weak self] in
                self?.openScreenRecordingSettings()
            },
            onToggleLaunchAtLogin: { [weak self] enabled in
                self?.setLaunchAtLogin(enabled)
            },
            onOpenLoginItems: { [weak self] in
                self?.openLoginItemsSettings()
            },
            onSetHotkeyRecording: { [weak self] recording in
                self?.setHotkeyRecordingActive(recording)
            },
            onUpdateHotkey: { [weak self] hotkey in
                self?.updateCaptureHotkey(hotkey) ?? false
            },
            onCheckForUpdates: { [weak self] in
                self?.openReleasesPage()
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        )
    }

    /// Returns `true` when the Menu Bar status item button is actually visible on screen
    /// (not clipped behind a MacBook notch or detached from its window).
    private func isStatusItemButtonVisible(_ button: NSStatusBarButton) -> Bool {
        guard let window = button.window,
              window.isVisible,
              button.bounds.width > 1,
              window.frame.width > 1,
              let screen = window.screen ?? NSScreen.main
        else {
            return false
        }
        return screen.frame.intersects(window.frame)
    }

    private func showPopover() {
        if let existing = popover, existing.isShown {
            NSApp.activate(ignoringOtherApps: true)
            existing.contentViewController?.view.window?.makeKey()
            return
        }
        if let existingWindow = fallbackWindow {
            NSApp.activate(ignoringOtherApps: true)
            existingWindow.makeKeyAndOrderFront(nil)
            return
        }

        state.hasScreenPermission = captureService.hasScreenRecordingPermission()
        state.launchAtLoginStatus = launchAtLoginManager.currentStatus()

        let hostingController = NSHostingController(rootView: makeMenuBarView())

        if let button = statusItem?.button, isStatusItemButtonVisible(button) {
            let pop = NSPopover()
            pop.behavior = .transient
            pop.animates = true
            pop.delegate = self
            pop.contentViewController = hostingController
            popover = pop

            NSApp.activate(ignoringOtherApps: true)
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            pop.contentViewController?.view.window?.makeKey()
            return
        }

        // Fallback when the Menu Bar icon is hidden behind a MacBook notch or overflow:
        // present a clean floating utility window centered on the active screen.
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 310, height: 520),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Snipr"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.contentViewController = hostingController
        panel.setContentSize(hostingController.view.fittingSize)
        panel.center()

        fallbackWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.teardownPopover()
            }
        }

        fallbackWindow = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.teardownPopover()
        }
    }

    private func closePopover() {
        popover?.performClose(nil)
        fallbackWindow?.orderOut(nil)
        teardownPopover()
    }

    private func teardownPopover() {
        if isRecordingHotkey {
            setHotkeyRecordingActive(false)
        }
        if let observer = fallbackWindowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            fallbackWindowCloseObserver = nil
        }
        fallbackWindow?.orderOut(nil)
        fallbackWindow?.contentViewController = nil
        fallbackWindow = nil
        popover?.contentViewController = nil
        popover = nil
    }

    private func teardownOverlay() {
        overlayController?.dismiss()
        overlayController = nil
    }

    private func showToast(message: String, symbol: String, onScreenFrame: CGRect) {
        let hud = toastHUD ?? ToastHUDWindow()
        toastHUD = hud
        hud.show(message: message, symbol: symbol, onScreenFrame: onScreenFrame) { [weak self] in
            self?.toastHUD = nil
        }
    }

    // MARK: - Capture Flow

    func startCapture() {
        guard !state.isCapturing, !isPresentingSavePanel else { return }

        if overlayController?.isPresented == true {
            teardownOverlay()
        }

        let popoverWasOpen = (popover?.isShown ?? false) || (fallbackWindow != nil)
        closePopover()

        state.isCapturing = true
        let showsCursor = state.preferences.showCursorInCapture

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.state.isCapturing = false }

            // If triggered from the popover, give AppKit a brief moment to close the popover
            // so it does not appear inside the frozen screenshot.
            if popoverWasOpen {
                try? await Task.sleep(for: .milliseconds(90))
            }

            do {
                // Let ScreenCaptureKit validate live permission directly rather than relying
                // on `CGPreflightScreenCaptureAccess()`, which macOS caches stale per-process.
                let captured = try await self.captureService.captureActiveDisplay(showsCursor: showsCursor)
                self.state.hasScreenPermission = true
                let controller = CaptureOverlayController()
                self.overlayController = controller
                controller.present(
                    display: captured,
                    preferences: self.state.preferences,
                    onCopy: { [weak self] display, cropRect, annotations, presentationStyle in
                        self?.copyFlattened(
                            captured: display,
                            cropRect: cropRect,
                            annotations: annotations,
                            presentationStyle: presentationStyle
                        )
                    },
                    onSave: { [weak self] display, cropRect, annotations, format, presentationStyle in
                        self?.saveFlattened(
                            captured: display,
                            cropRect: cropRect,
                            annotations: annotations,
                            format: format,
                            presentationStyle: presentationStyle
                        )
                    },
                    onQuickSave: { [weak self] display, cropRect, annotations, format, presentationStyle in
                        self?.quickSaveFlattened(
                            captured: display,
                            cropRect: cropRect,
                            annotations: annotations,
                            format: format,
                            presentationStyle: presentationStyle
                        )
                    },
                    onOCR: { [weak self] display, cropRect, redactions in
                        self?.extractTextOCR(captured: display, cropRect: cropRect, redactions: redactions)
                    },
                    onDismiss: { [weak self] in
                        self?.overlayController = nil
                    }
                )
            } catch ScreenCaptureError.permissionDenied {
                Self.logger.notice("Screen recording permission missing")
                self.state.hasScreenPermission = false
                self.captureService.requestScreenRecordingPermission()
                self.presentPermissionAlert()
            } catch {
                Self.logger.error("Capture failed: \(error.localizedDescription, privacy: .public)")
                self.state.lastStatusMessage = error.localizedDescription
                self.presentErrorAlert(
                    title: "No se pudo capturar la pantalla",
                    message: error.localizedDescription
                )
            }
        }
    }

    // MARK: - Flatten, Copy & Save

    func copyFlattened(
        captured: CapturedDisplay,
        cropRect: CGRect,
        annotations: [AnnotationItem],
        presentationStyle: PresentationStyle
    ) {
        let screenFrame = captured.screenFrame
        let scaleFactor = captured.scaleFactor
        let renderer = self.renderer
        let exporter = self.exporter

        // Dismiss immediately so the overlay disappears with zero lag and drops
        // its references to the full-screen display before encoding runs off-main.
        teardownOverlay()

        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                let pngData = try await Task.detached(priority: .userInitiated) {
                    defer { renderer.releaseCachedResources() }
                    let flattened = try renderer.render(
                        baseImage: captured.image,
                        displaySize: captured.logicalSize,
                        cropRect: cropRect,
                        annotations: annotations,
                        presentationStyle: presentationStyle
                    )
                    return exporter.prepareClipboardPNG(flattened, scaleFactor: scaleFactor)
                }.value

                let copied = exporter.writeClipboardPNG(pngData, scaleFactor: scaleFactor)

                if copied {
                    self.state.lastStatusMessage = "Copiado al portapapeles"
                    self.showToast(
                        message: "Copiado al portapapeles",
                        symbol: "checkmark.circle.fill",
                        onScreenFrame: screenFrame
                    )
                } else {
                    self.presentErrorAlert(
                        title: "Error al copiar",
                        message: "No se pudo escribir la captura en el portapapeles."
                    )
                }
            } catch {
                self.presentErrorAlert(
                    title: "Error al renderizar la captura",
                    message: error.localizedDescription
                )
            }
        }
    }

    func saveFlattened(
        captured: CapturedDisplay,
        cropRect: CGRect,
        annotations: [AnnotationItem],
        format: ExportFormat,
        presentationStyle: PresentationStyle
    ) {
        guard !isPresentingSavePanel else { return }
        isPresentingSavePanel = true

        let screenFrame = captured.screenFrame
        let scaleFactor = captured.scaleFactor
        let quality = state.preferences.compressionQuality
        let suggestedName = exporter.suggestedFilename(format: format, date: Date())
        let renderer = self.renderer
        let exporter = self.exporter

        // Dismiss immediately so the overlay never sits behind NSSavePanel.
        teardownOverlay()

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPresentingSavePanel = false }

            let flattened: CGImage
            do {
                flattened = try await Task.detached(priority: .userInitiated) {
                    defer { renderer.releaseCachedResources() }
                    return try renderer.render(
                        baseImage: captured.image,
                        displaySize: captured.logicalSize,
                        cropRect: cropRect,
                        annotations: annotations,
                        presentationStyle: presentationStyle
                    )
                }.value
            } catch {
                self.presentErrorAlert(
                    title: "Error al renderizar la captura",
                    message: error.localizedDescription
                )
                return
            }

            NSApp.activate(ignoringOtherApps: true)

            let savePanel = NSSavePanel()
            savePanel.title = "Guardar captura"
            savePanel.nameFieldStringValue = suggestedName
            savePanel.allowedContentTypes = [format.utType]
            savePanel.canCreateDirectories = true
            savePanel.isExtensionHidden = false
            if let rememberedDirectory = exporter.validatedSaveDirectory(
                from: self.state.preferences.lastSaveDirectoryPath
            ) {
                savePanel.directoryURL = rememberedDirectory
            }
            savePanel.makeKeyAndOrderFront(nil)

            let response = await savePanel.begin()
            guard response == .OK, let destinationURL = savePanel.url else {
                return
            }

            do {
                try await Task.detached(priority: .userInitiated) {
                    let encodedData = try exporter.encode(
                        flattened,
                        format: format,
                        quality: quality,
                        scaleFactor: scaleFactor
                    )
                    try encodedData.write(to: destinationURL, options: .atomic)
                }.value

                self.state.preferences.lastSaveDirectoryPath = destinationURL
                    .deletingLastPathComponent()
                    .resolvingSymlinksInPath()
                    .standardizedFileURL
                    .path

                let message = "Guardado · \(format.displayName)"
                self.state.lastStatusMessage = message
                self.showToast(
                    message: message,
                    symbol: "arrow.down.circle.fill",
                    onScreenFrame: screenFrame
                )
            } catch {
                self.presentErrorAlert(
                    title: "No se pudo guardar el archivo",
                    message: error.localizedDescription
                )
            }
        }
    }

    func quickSaveFlattened(
        captured: CapturedDisplay,
        cropRect: CGRect,
        annotations: [AnnotationItem],
        format: ExportFormat,
        presentationStyle: PresentationStyle
    ) {
        guard let saveDirectory = exporter.validatedSaveDirectory(
            from: state.preferences.lastSaveDirectoryPath
        ) else {
            // First time or previously chosen folder is unavailable: fall back seamlessly to NSSavePanel.
            saveFlattened(
                captured: captured,
                cropRect: cropRect,
                annotations: annotations,
                format: format,
                presentationStyle: presentationStyle
            )
            return
        }

        let screenFrame = captured.screenFrame
        let scaleFactor = captured.scaleFactor
        let quality = state.preferences.compressionQuality
        let saveDirectoryPath = saveDirectory.path
        let renderer = self.renderer
        let exporter = self.exporter

        teardownOverlay()

        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    defer { renderer.releaseCachedResources() }
                    let flattened = try renderer.render(
                        baseImage: captured.image,
                        displaySize: captured.logicalSize,
                        cropRect: cropRect,
                        annotations: annotations,
                        presentationStyle: presentationStyle
                    )
                    let encodedData = try exporter.encode(
                        flattened,
                        format: format,
                        quality: quality,
                        scaleFactor: scaleFactor
                    )
                    // Exclusive POSIX write (O_DIRECTORY | O_NOFOLLOW + O_CREAT | O_EXCL | O_NOFOLLOW, 0600)
                    // prevents TOCTOU clobbering and symlink-swap attacks.
                    return try exporter.writeExclusively(
                        encodedData,
                        toDirectoryPath: saveDirectoryPath,
                        format: format
                    )
                }.value

                let message = "Guardado rápido · \(format.displayName)"
                self.state.lastStatusMessage = message
                self.showToast(
                    message: message,
                    symbol: "arrow.down.circle.fill",
                    onScreenFrame: screenFrame
                )
            } catch {
                self.presentErrorAlert(
                    title: "No se pudo guardar el archivo",
                    message: error.localizedDescription
                )
            }
        }
    }

    func extractTextOCR(
        captured: CapturedDisplay,
        cropRect: CGRect,
        redactions: [AnnotationItem]
    ) {
        let screenFrame = captured.screenFrame
        let renderer = self.renderer
        let exporter = self.exporter
        let ocrService = self.ocrService

        teardownOverlay()

        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                let recognizedText = try await Task.detached(priority: .userInitiated) {
                    defer { renderer.releaseCachedResources() }
                    // Render user redactions (.solid / .blur) before OCR so censored secrets
                    // can NEVER be extracted to the clipboard.
                    let redactedCrop = try renderer.render(
                        baseImage: captured.image,
                        displaySize: captured.logicalSize,
                        cropRect: cropRect,
                        annotations: redactions
                    )
                    return try ocrService.recognizeText(in: redactedCrop)
                }.value

                let trimmed = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let copied = exporter.copyTextToClipboard(trimmed)
                    if copied {
                        let message = "Texto copiado (OCR)"
                        self.state.lastStatusMessage = message
                        self.showToast(
                            message: message,
                            symbol: "text.viewfinder",
                            onScreenFrame: screenFrame
                        )
                    } else {
                        self.presentErrorAlert(
                            title: "Error al copiar",
                            message: "No se pudo copiar el texto extraído al portapapeles."
                        )
                    }
                } else {
                    let message = "Sin texto detectado"
                    self.state.lastStatusMessage = message
                    self.showToast(
                        message: message,
                        symbol: "text.viewfinder",
                        onScreenFrame: screenFrame
                    )
                }
            } catch {
                self.presentErrorAlert(
                    title: "Error al extraer texto (OCR)",
                    message: error.localizedDescription
                )
            }
        }
    }

    // MARK: - Permissions & Alerts

    func openScreenRecordingSettings() {
        closePopover()
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func presentPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Permiso de Grabación de Pantalla requerido"
        alert.informativeText = """
        Snipr necesita permiso de Grabación de Pantalla para congelar tu escritorio con ScreenCaptureKit.

        Activa Snipr en Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla y audio del sistema. Si ya aparece activado tras actualizar, desactívalo y vuélvelo a activar, y luego haz clic en «Reiniciar Snipr».
        """
        alert.addButton(withTitle: "Abrir Ajustes del Sistema")
        alert.addButton(withTitle: "Reiniciar Snipr")
        alert.addButton(withTitle: "Cancelar")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openScreenRecordingSettings()
        } else if response == .alertSecondButtonReturn {
            relaunchSelf()
        }
    }

    private func relaunchSelf() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["--relaunch"]

        Task { @MainActor in
            _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
            NSApplication.shared.terminate(nil)
        }
    }

    private func presentErrorAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Aceptar")
        alert.runModal()
    }
}
