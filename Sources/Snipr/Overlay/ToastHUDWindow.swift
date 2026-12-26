import AppKit

/// Pure-AppKit non-activating frosted-glass confirmation pill displayed briefly after
/// launch, copying, or saving.
///
/// Built with `NSVisualEffectView` + `NSTextField` (zero SwiftUI / AttributeGraph runtime
/// initialization at boot), keeping idle startup memory footprint minimal.
@MainActor
final class ToastHUDWindow {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var onFinished: (() -> Void)?

    func show(
        message: String,
        symbol: String = "checkmark.circle.fill",
        onScreenFrame screenFrame: CGRect? = nil,
        onFinished: (() -> Void)? = nil
    ) {
        dismissTask?.cancel()
        dismissTask = nil

        teardownPanel()
        self.onFinished = onFinished

        let contentView = buildPillView(message: message, symbol: symbol)
        let panelSize = contentView.frame.size

        let targetFrame: CGRect
        if let screenFrame,
           let matchedScreen = NSScreen.screens.first(where: { $0.frame.equalTo(screenFrame) }) {
            targetFrame = matchedScreen.visibleFrame
        } else {
            targetFrame = screenFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        }
        let origin = CGPoint(
            x: round(targetFrame.midX - panelSize.width / 2),
            y: round(targetFrame.minY + 42)
        )

        let hudPanel = NSPanel(
            contentRect: NSRect(origin: origin, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.level = .statusBar
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = true
        hudPanel.ignoresMouseEvents = true
        hudPanel.hidesOnDeactivate = false
        hudPanel.isReleasedWhenClosed = false
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        hudPanel.contentView = contentView
        hudPanel.alphaValue = 0
        hudPanel.orderFrontRegardless()

        self.panel = hudPanel

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hudPanel.animator().alphaValue = 1
        }

        dismissTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(850))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.fadeOutAndDismiss()
        }
    }

    func hideImmediately() {
        dismissTask?.cancel()
        dismissTask = nil
        teardownPanel()
    }

    private func buildPillView(message: String, symbol: String) -> NSView {
        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.sizeToFit()

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let iconImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(iconConfig)
        let imageView = NSImageView()
        imageView.image = iconImage
        imageView.contentTintColor = NSColor(srgbRed: 0.20, green: 0.84, blue: 0.44, alpha: 1.0)
        imageView.frame = NSRect(x: 0, y: 0, width: 16, height: 16)

        let horizontalPad: CGFloat = 16
        let verticalPad: CGFloat = 10
        let spacing: CGFloat = 8
        let pillWidth = max(160, horizontalPad * 2 + 16 + spacing + ceil(label.frame.width))
        let pillHeight = max(38, verticalPad * 2 + ceil(label.frame.height))

        let pill = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: pillWidth, height: pillHeight))
        pill.material = .hudWindow
        pill.blendingMode = .behindWindow
        pill.state = .active
        pill.appearance = NSAppearance(named: .darkAqua)
        pill.wantsLayer = true
        pill.layer?.cornerRadius = pillHeight * 0.5
        pill.layer?.masksToBounds = true
        pill.layer?.borderWidth = 1.0
        pill.layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor

        let contentStartX = round((pillWidth - (16 + spacing + label.frame.width)) * 0.5)
        imageView.frame = NSRect(
            x: contentStartX,
            y: round((pillHeight - 16) * 0.5),
            width: 16,
            height: 16
        )
        label.frame = NSRect(
            x: contentStartX + 16 + spacing,
            y: round((pillHeight - label.frame.height) * 0.5),
            width: ceil(label.frame.width),
            height: ceil(label.frame.height)
        )

        pill.addSubview(imageView)
        pill.addSubview(label)
        return pill
    }

    private func fadeOutAndDismiss() {
        guard let currentPanel = panel else { return }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            currentPanel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.panel === currentPanel else { return }
                self.teardownPanel()
            }
        }
    }

    private func teardownPanel() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        let callback = onFinished
        onFinished = nil
        callback?()
    }
}
