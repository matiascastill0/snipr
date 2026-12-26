import AppKit
import SniprCore
import SwiftUI

/// Apple-minimalist frosted-glass floating toolbar anchored near the active selection.
struct FloatingToolbarView: View {
    @Bindable var session: OverlaySession
    let onCopy: () -> Void
    let onSave: () -> Void
    let onQuickSave: () -> Void
    let onOCR: () -> Void
    let onCancel: () -> Void

    private static let orderedTools: [AnnotationTool] = [
        .select, .rectangle, .arrow, .pen, .highlighter, .step, .text, .blur
    ]

    var body: some View {
        HStack(spacing: 7) {
            toolStrip

            toolbarDivider

            if session.shouldShowBlurStylePicker {
                blurStylePicker
            } else {
                colorStrip
                strokeWidthStrip
            }

            toolbarDivider

            historyControls

            toolbarDivider

            exportControls
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.26))
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                }
        }
        .shadow(color: .black.opacity(0.32), radius: 18, x: 0, y: 8)
        .environment(\.colorScheme, .dark)
        .onHover { inside in
            if inside {
                NSCursor.arrow.set()
            }
        }
    }

    // MARK: - Tool Strip

    private var toolStrip: some View {
        HStack(spacing: 2) {
            ForEach(Self.orderedTools) { tool in
                ToolbarIconButton(
                    symbolName: tool.symbolName,
                    isSelected: session.activeTool == tool,
                    tooltip: "\(tool.displayName) (\(tool.shortcutHint))"
                ) {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        session.selectTool(tool)
                    }
                }
            }
        }
    }

    // MARK: - Color & Stroke Style Controls

    private var colorStrip: some View {
        HStack(spacing: 5) {
            ForEach(AnnotationColor.allCases) { color in
                ColorDotButton(
                    color: color,
                    isSelected: session.activeColor == color
                ) {
                    session.activeColor = color
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var strokeWidthStrip: some View {
        HStack(spacing: 2) {
            ForEach(StrokeWidth.allCases) { width in
                Button {
                    session.activeStrokeWidth = width
                } label: {
                    Text(width.label)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(session.activeStrokeWidth == width ? .white : .white.opacity(0.68))
                        .frame(width: 22, height: 22)
                        .background {
                            if session.activeStrokeWidth == width {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.white.opacity(0.22))
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(strokeWidthTooltip(for: width))
            }
        }
    }

    private func strokeWidthTooltip(for width: StrokeWidth) -> String {
        switch session.activeTool {
        case .step, .text:
            return "Tamaño \(width.label)"
        default:
            return "Grosor \(width.label)"
        }
    }

    private var blurStylePicker: some View {
        HStack(spacing: 3) {
            ForEach(BlurStyle.allCases) { style in
                let isSelected = session.blurStyle == style
                Button {
                    session.blurStyle = style
                } label: {
                    Text(style.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(Color.white.opacity(0.22))
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background {
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.08))
        }
    }

    // MARK: - Undo / Redo

    private var historyControls: some View {
        HStack(spacing: 3) {
            ToolbarIconButton(
                symbolName: "arrow.uturn.backward",
                isSelected: false,
                isDisabled: !session.history.canUndo,
                tooltip: "Deshacer (⌘Z)"
            ) {
                session.undo()
            }

            ToolbarIconButton(
                symbolName: "arrow.uturn.forward",
                isSelected: false,
                isDisabled: !session.history.canRedo,
                tooltip: "Rehacer (⌘⇧Z)"
            ) {
                session.redo()
            }

            if session.selectedAnnotationID != nil {
                ToolbarIconButton(
                    symbolName: "trash",
                    isSelected: false,
                    tooltip: "Eliminar elemento seleccionado (⌫)"
                ) {
                    session.deleteSelectedAnnotation()
                }
            }
        }
    }

    // MARK: - Export Controls

    private var exportControls: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(PresentationStyle.allCases) { style in
                    Button {
                        session.presentationStyle = style
                    } label: {
                        HStack {
                            Text(style.displayName)
                            if session.presentationStyle == style {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: session.presentationStyle.isEnabled ? "rectangle.inset.filled" : "rectangle")
                        .font(.system(size: 11, weight: .semibold))
                    Text(session.presentationStyle.displayName)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.white.opacity(0.95))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            session.presentationStyle.isEnabled
                                ? Color.white.opacity(0.22)
                                : Color.white.opacity(0.10)
                        )
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Estilo de borde y presentación (M)")

            Menu {
                ForEach(ExportFormat.allCases) { format in
                    Button {
                        session.selectedExportFormat = format
                    } label: {
                        HStack {
                            Text(format.displayName)
                            if session.selectedExportFormat == format {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(session.selectedExportFormat.displayName)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .opacity(0.75)
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.11))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Formato de exportación")

            ToolbarIconButton(
                symbolName: "text.viewfinder",
                isSelected: false,
                tooltip: "Extraer texto · OCR offline (O)"
            ) {
                onOCR()
            }

            ToolbarIconButton(
                symbolName: "square.and.arrow.down",
                isSelected: false,
                tooltip: "Guardar como \(session.selectedExportFormat.displayName) (⌘S · ⇧⌘S rápido)"
            ) {
                if NSEvent.modifierFlags.contains(.shift) {
                    onQuickSave()
                } else {
                    onSave()
                }
            }

            Button(action: onCopy) {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("Copiar")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    Capsule(style: .continuous)
                        .fill(Color(red: 0.04, green: 0.52, blue: 1.0))
                        .overlay {
                            Capsule(style: .continuous)
                                .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
                        }
                }
            }
            .buttonStyle(.plain)
            .help("Copiar al portapapeles (⌘C o ↵)")

            ToolbarIconButton(
                symbolName: "xmark",
                isSelected: false,
                tooltip: "Cancelar (Esc)"
            ) {
                onCancel()
            }
        }
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 20)
    }
}

// MARK: - Subcomponents

private struct ToolbarIconButton: View {
    let symbolName: String
    let isSelected: Bool
    var isDisabled: Bool = false
    let tooltip: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: 28, height: 28)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(backgroundColor)
                }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(tooltip)
    }

    private var foregroundColor: Color {
        if isDisabled {
            return .white.opacity(0.28)
        }
        return isSelected ? .white : .white.opacity(0.84)
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.white.opacity(0.24)
        }
        if isHovering && !isDisabled {
            return Color.white.opacity(0.12)
        }
        return .clear
    }
}

private struct ColorDotButton: View {
    let color: AnnotationColor
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let rgba = color.rgba
        let swatch = Color(red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)

        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle()
                        .strokeBorder(Color.white, lineWidth: 1.8)
                        .frame(width: 19, height: 19)
                }

                Circle()
                    .fill(swatch)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.white.opacity(color == .black ? 0.45 : 0.2), lineWidth: 0.75)
                    }
                    .frame(width: 13, height: 13)
                    .scaleEffect(isHovering && !isSelected ? 1.12 : 1.0)
            }
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}
