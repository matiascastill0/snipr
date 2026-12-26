import AppKit
import SniprCore
import SwiftUI

/// Native AppKit `NSTextField` subclass that deterministically acquires first-responder
/// status inside borderless `.screenSaver` `NSPanel` windows (where SwiftUI `@FocusState`
/// frequently fails to attach the field editor).
final class FocusableInlineTextField: NSTextField {
    var shouldClaimFocus = true

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, shouldClaimFocus else { return }
        claimFocus(selectEnd: true)
    }

    func claimFocus(selectEnd: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if !window.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
            if window.firstResponder !== self.currentEditor() {
                window.makeFirstResponder(self)
            }
            if let editor = self.currentEditor() as? NSTextView {
                editor.insertionPointColor = self.textColor ?? .white
                if selectEnd {
                    let end = (editor.string as NSString).length
                    editor.selectedRange = NSRange(location: end, length: 0)
                }
            }
        }
    }
}

/// Deterministic, IME-safe inline text field for placing and editing `.text` annotations
/// directly on top of the frozen screenshot overlay.
struct InlineAnnotationTextField: NSViewRepresentable {
    @Binding var text: String
    let color: AnnotationColor
    let fontSize: CGFloat
    let maxWidth: CGFloat
    let focusToken: UUID
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> FocusableInlineTextField {
        let field = FocusableInlineTextField(frame: .zero)
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.allowsEditingTextAttributes = false
        field.importsGraphics = false
        field.stringValue = text
        applyAppearance(to: field)
        context.coordinator.lastFocusToken = focusToken
        return field
    }

    func updateNSView(_ nsView: FocusableInlineTextField, context: Context) {
        context.coordinator.parent = self
        applyAppearance(to: nsView)

        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() as? NSTextView {
                let end = (text as NSString).length
                editor.selectedRange = NSRange(location: end, length: 0)
            }
        }

        if let editor = nsView.currentEditor() as? NSTextView {
            editor.insertionPointColor = resolvedNSColor(for: color)
        }

        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            nsView.claimFocus(selectEnd: true)
        } else if let window = nsView.window, window.firstResponder !== nsView.currentEditor() {
            nsView.claimFocus(selectEnd: false)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FocusableInlineTextField, context: Context) -> CGSize? {
        let font = NSFont.systemFont(ofSize: clampedFontSize, weight: .semibold)
        let sample = text.isEmpty ? "Escribe…" : text
        let measured = (sample as NSString).size(withAttributes: [.font: font])
        let width = min(max(ceil(measured.width) + 18.0, 110.0), maxWidth)
        let height = ceil(max(measured.height, font.ascender - font.descender)) + 4.0
        return CGSize(width: width, height: height)
    }

    private var clampedFontSize: CGFloat {
        fontSize.isFinite ? min(max(fontSize, 10.0), 72.0) : 18.0
    }

    private func resolvedNSColor(for color: AnnotationColor) -> NSColor {
        let rgba = color.rgba
        return NSColor(srgbRed: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
    }

    private func applyAppearance(to field: FocusableInlineTextField) {
        let font = NSFont.systemFont(ofSize: clampedFontSize, weight: .semibold)
        let nsColor = resolvedNSColor(for: color)
        let placeholderColor: NSColor = (color == .black)
            ? NSColor.black.withAlphaComponent(0.38)
            : NSColor.white.withAlphaComponent(0.45)

        field.font = font
        field.textColor = nsColor
        field.placeholderAttributedString = NSAttributedString(
            string: "Escribe…",
            attributes: [
                .font: font,
                .foregroundColor: placeholderColor
            ]
        )
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineAnnotationTextField
        var lastFocusToken: UUID?

        init(parent: InlineAnnotationTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            var bounded = field.stringValue
            var didClamp = false

            if bounded.unicodeScalars.count > AnnotationKind.maxTextScalarCount {
                bounded = String(bounded.unicodeScalars.prefix(AnnotationKind.maxTextScalarCount))
                didClamp = true
            }
            if bounded.count > AnnotationKind.maxTextLength {
                bounded = String(bounded.prefix(AnnotationKind.maxTextLength))
                didClamp = true
            }

            if didClamp {
                field.stringValue = bounded
                if let editor = field.currentEditor() as? NSTextView {
                    let end = (bounded as NSString).length
                    editor.selectedRange = NSRange(location: end, length: 0)
                }
            }

            if parent.text != bounded {
                parent.text = bounded
            }
            field.invalidateIntrinsicContentSize()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onCommit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }
}
