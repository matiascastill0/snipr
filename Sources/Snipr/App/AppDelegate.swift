import AppKit
import SniprCore
import SwiftUI

/// Central macOS application delegate coordinating the menu bar popover,
/// global hotkey, ScreenCaptureKit snapshot, overlay editor, and export pipeline.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = SniprState()

    private let captureService = ScreenCaptureKitService()
    private let renderer = AnnotationRenderer()
    private let exporter = ImageExporter()
    private let hotkeyManager = GlobalHotkeyManager()
    private let overlayController = CaptureOverlayController()
    private let toastHUD = ToastHUDWindow()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var isPresentingSavePanel = false

    // MARK: - NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.hasScreenPermission = captureService.hasScreenRecordingPermission()
        setupStatusItemAndPopover()
        registerGlobalHotkey()
    }

    func applicationWillTerminate(_ notification: Notification) {
        overlayController.dismiss()
        toastHUD.hideImmediately()
        hotkeyManager.unregister()
    }

    // MARK: - Menu Bar Setup

    private func setupStatusItemAndPopover() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let icon = NSImage(
                systemSymbolName: "camera.viewfinder",
                accessibilityDescription: "Snipr"
            )?.withSymbolConfiguration(symbolConfig)
            icon?.isTemplate = true

            button.image = icon
            button.toolTip = "Snipr · Captura de pantalla (⌘⇧2)"
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item

        let menuBarView = MenuBarView(
            state: state,
            onStartCapture: { [weak self] in
                self?.startCapture()
            },
            onOpenPermissions: { [weak self] in
                self?.openScreenRecordingSettings()
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        )

        let hostingController = NSHostingController(rootView: menuBarView)
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = hostingController
        popover = pop
    }

    private func registerGlobalHotkey() {
        let registered = hotkeyManager.registerDefaultCaptureHotkey { [weak self] in
            self?.startCapture()
        }
        if !registered {
            state.lastStatusMessage = "Atajo ⌘⇧2 en uso por otra app"
        }
    }

    @objc
    private func togglePopover(_ sender: AnyObject?) {
        guard let pop = popover, let button = statusItem?.button else { return }

        if pop.isShown {
            pop.performClose(sender)
        } else {
            state.hasScreenPermission = captureService.hasScreenRecordingPermission()
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            pop.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Capture Flow

    func startCapture() {
        guard !state.isCapturing, !isPresentingSavePanel else { return }

        if overlayController.isPresented {
            overlayController.dismiss()
        }

        let popoverWasOpen = popover?.isShown ?? false
        popover?.performClose(nil)

        let permitted = captureService.hasScreenRecordingPermission()
        state.hasScreenPermission = permitted
        guard permitted else {
            captureService.requestScreenRecordingPermission()
            presentPermissionAlert()
            return
        }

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
                let captured = try await self.captureService.captureActiveDisplay(showsCursor: showsCursor)
                self.overlayController.present(
                    display: captured,
                    preferences: self.state.preferences,
                    onCopy: { [weak self] display, cropRect, annotations in
                        self?.copyFlattened(captured: display, cropRect: cropRect, annotations: annotations)
                    },
                    onSave: { [weak self] display, cropRect, annotations, format in
                        self?.saveFlattened(
                            captured: display,
                            cropRect: cropRect,
                            annotations: annotations,
                            format: format
                        )
                    }
                )
            } catch ScreenCaptureError.permissionDenied {
                self.state.hasScreenPermission = false
                self.captureService.requestScreenRecordingPermission()
                self.presentPermissionAlert()
            } catch {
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
        annotations: [AnnotationItem]
    ) {
        let screenFrame = captured.screenFrame
        let scaleFactor = captured.scaleFactor
        let renderer = self.renderer
        let exporter = self.exporter

        // Dismiss immediately so the overlay disappears with zero lag and drops
        // its references to the full-screen display before encoding runs off-main.
        overlayController.dismiss()

        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                let payloads = try await Task.detached(priority: .userInitiated) {
                    let flattened = try renderer.render(
                        baseImage: captured.image,
                        displaySize: captured.logicalSize,
                        cropRect: cropRect,
                        annotations: annotations
                    )
                    return exporter.prepareClipboardPayloads(flattened, scaleFactor: scaleFactor)
                }.value

                let copied = exporter.writeClipboardPayloads(png: payloads.png, tiff: payloads.tiff)

                if copied {
                    self.state.lastStatusMessage = "Copiado al portapapeles"
                    self.toastHUD.show(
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
        format: ExportFormat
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
        overlayController.dismiss()

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPresentingSavePanel = false }

            let flattened: CGImage
            do {
                flattened = try await Task.detached(priority: .userInitiated) {
                    try renderer.render(
                        baseImage: captured.image,
                        displaySize: captured.logicalSize,
                        cropRect: cropRect,
                        annotations: annotations
                    )
                }.value
            } catch {
                self.presentErrorAlert(
                    title: "Error al renderizar la captura",
                    message: error.localizedDescription
                )
                return
            }

            NSApplication.shared.activate()

            let savePanel = NSSavePanel()
            savePanel.title = "Guardar captura"
            savePanel.nameFieldStringValue = suggestedName
            savePanel.allowedContentTypes = [format.utType]
            savePanel.canCreateDirectories = true
            savePanel.isExtensionHidden = false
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

                let message = "Guardado · \(format.displayName)"
                self.state.lastStatusMessage = message
                self.toastHUD.show(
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

    // MARK: - Permissions & Alerts

    func openScreenRecordingSettings() {
        popover?.performClose(nil)
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func presentPermissionAlert() {
        NSApplication.shared.activate()

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Permiso de Grabación de Pantalla requerido"
        alert.informativeText = """
        Snipr necesita permiso de Grabación de Pantalla para congelar tu escritorio con ScreenCaptureKit.

        Activa Snipr en Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla y audio del sistema.
        """
        alert.addButton(withTitle: "Abrir Ajustes del Sistema")
        alert.addButton(withTitle: "Cancelar")

        if alert.runModal() == .alertFirstButtonReturn {
            openScreenRecordingSettings()
        }
    }

    private func presentErrorAlert(title: String, message: String) {
        NSApplication.shared.activate()

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Aceptar")
        alert.runModal()
    }
}
