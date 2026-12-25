import AppKit
import SwiftUI

/// Non-activating frosted-glass confirmation pill displayed briefly after copying or saving.
///
/// Ignores mouse events so it never interrupts the user's workflow and releases its
/// panel and SwiftUI view tree as soon as the fade-out animation finishes.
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

        // Tear down any currently visible toast cleanly before showing the new one.
        teardownPanel()
        self.onFinished = onFinished

        let pillView = ToastPillView(message: message, symbol: symbol)
        let hostingView = NSHostingView(rootView: pillView)
        let fittingSize = hostingView.fittingSize
        let panelSize = NSSize(
            width: max(fittingSize.width, 160),
            height: max(fittingSize.height, 42)
        )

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
        hudPanel.hasShadow = false
        hudPanel.ignoresMouseEvents = true
        hudPanel.hidesOnDeactivate = false
        hudPanel.isReleasedWhenClosed = false
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        hostingView.frame = NSRect(origin: .zero, size: panelSize)
        hudPanel.contentView = hostingView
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

private struct ToastPillView: View {
    let message: String
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(red: 0.20, green: 0.84, blue: 0.44))

            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.32))
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                }
        }
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 6)
        .padding(10) // Room for soft drop shadow inside borderless panel
        .environment(\.colorScheme, .dark)
    }
}
