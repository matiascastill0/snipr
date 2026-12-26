import AppKit
import SniprCore
import CoreGraphics
import SwiftUI

/// Full-display interactive screenshot overlay view.
///
/// Renders the frozen Retina display at 1:1 sharpness, handles region selection,
/// 8-handle resizing, live 120fps vector & blur annotation previews, and intelligent
/// positioning of the frosted-glass floating toolbar.
struct SelectionAndCanvasView: View {
    let display: CapturedDisplay
    @Bindable var session: OverlaySession
    let onCopy: () -> Void
    let onSave: () -> Void
    let onQuickSave: () -> Void
    let onOCR: () -> Void
    let onCancel: () -> Void

    @State private var toolbarSize: CGSize = CGSize(width: 760, height: 44)
    @State private var isDraggingCanvas = false
    @State private var isMovingSelection = false
    @State private var isDraggingAnnotation = false
    @State private var pendingInteractItem: AnnotationItem?
    @State private var didHandleClickTool = false
    @State private var pendingStepLocation: CGPoint?
    @State private var pendingTextLocation: CGPoint?
    @State private var pendingDoubleClickEditItem: AnnotationItem?
    @State private var lastSelectClickTime: TimeInterval = 0
    @State private var lastSelectClickItemID: UUID?
    @State private var activeResizeHandle: OverlaySession.ResizeHandle?
    @State private var activeAnnotationHandle: AnnotationHandle?

    private static let overlayCoordinateSpace = "SniprOverlaySpace"

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 1. Frozen 1:1 Retina screenshot backdrop
            Image(decorative: display.image, scale: display.scaleFactor)
                .interpolation(.none)
                .resizable()
                .frame(width: display.logicalSize.width, height: display.logicalSize.height)
                .allowsHitTesting(false)

            // 2. Split live annotations into committed + draft canvases so 120fps drawing
            // is O(1) and never re-tessellates committed strokes on mouse move.
            committedAnnotationCanvas
                .frame(width: display.logicalSize.width, height: display.logicalSize.height)
                .allowsHitTesting(false)

            draftAnnotationCanvas
                .frame(width: display.logicalSize.width, height: display.logicalSize.height)
                .allowsHitTesting(false)

            // 3. Dimmed backdrop with crisp evenOdd cutout over selection
            dimmedBackdrop
                .frame(width: display.logicalSize.width, height: display.logicalSize.height)
                .allowsHitTesting(false)

            // 4. Primary canvas gesture surface (selecting, annotating, or moving selection)
            canvasGestureSurface

            // 5. Initial instruction hint pill before user drags
            if session.phase == .selecting && session.selectionRect == nil {
                initialHintPill
                    .position(x: display.logicalSize.width / 2, y: 58)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 6. Selection chrome: hairline border, dimensions badge, and 8 resize handles
            if let rect = session.selectionRect, rect.width >= 1, rect.height >= 1 {
                selectionChrome(for: rect)
            }

            // 6.25. Selected annotation outline & corner/endpoint handles
            if session.phase == .editing,
               !session.isEditingText,
               let selected = session.selectedAnnotation
            {
                annotationSelectionChrome(for: selected)
            }

            // 6.5. Inline floating frosted-glass text editor (native AppKit NSTextField)
            if let textEdit = session.activeTextEdit {
                inlineTextEditor(for: textEdit)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
            }

            // 7. Frosted-glass floating toolbar (shown once selection is complete)
            if session.phase == .editing, let rect = session.selectionRect {
                let center = toolbarCenter(for: rect)
                FloatingToolbarView(
                    session: session,
                    onCopy: onCopy,
                    onSave: onSave,
                    onQuickSave: onQuickSave,
                    onOCR: onOCR,
                    onCancel: onCancel
                )
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { newSize in
                    if newSize.width > 0, newSize.height > 0 {
                        toolbarSize = newSize
                    }
                }
                .offset(
                    x: round(center.x - toolbarSize.width / 2),
                    y: round(center.y - toolbarSize.height / 2)
                )
                .allowsHitTesting(!session.isInteracting)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(width: display.logicalSize.width, height: display.logicalSize.height)
        .ignoresSafeArea()
        .coordinateSpace(.named(Self.overlayCoordinateSpace))
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: session.phase)
    }

    // MARK: - Live Annotation Canvases

    private var committedAnnotationCanvas: some View {
        let items = session.history.items
        let hiddenEditingID = session.editingAnnotation?.id
        let hiddenTextID = session.activeTextEdit?.editingItemID
        return Canvas(opaque: false, rendersAsynchronously: false) { context, _ in
            for item in items {
                if item.id == hiddenEditingID || item.id == hiddenTextID {
                    continue
                }
                draw(item: item, isDraft: false, in: &context)
            }
        }
    }

    private var draftAnnotationCanvas: some View {
        let editing = session.editingAnnotation
        let draft = session.draftAnnotation
        return Canvas(opaque: false, rendersAsynchronously: false) { context, _ in
            if let editing {
                draw(item: editing, isDraft: true, in: &context)
            }
            if let draft {
                draw(item: draft, isDraft: true, in: &context)
            }
        }
    }

    private func draw(item: AnnotationItem, isDraft: Bool, in context: inout GraphicsContext) {
        let color = swiftUIColor(for: item.color)
        let lineWidth = item.strokeWidth.pointWidth

        switch item.kind {
        case .rectangle(let origin, let end):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            guard rect.width > 0.5 || rect.height > 0.5 else { return }
            let path = Path(roundedRect: rect, cornerRadius: 3)
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )

        case .arrow(let start, let end):
            drawArrow(from: start, to: end, color: color, lineWidth: lineWidth, in: &context)

        case .pen(let points):
            guard let path = smoothPath(for: points) else { return }
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )

        case .highlighter(let points):
            guard let path = smoothPath(for: points) else { return }
            context.stroke(
                path,
                with: .color(color.opacity(0.36)),
                style: StrokeStyle(lineWidth: lineWidth * 3.6, lineCap: .round, lineJoin: .round)
            )

        case .step(let center, let number):
            drawStep(center: center, number: number, item: item, in: &context)

        case .text(let origin, let content, let fontSize):
            drawText(origin: origin, content: content, fontSize: fontSize, item: item, in: &context)

        case .blur(let origin, let end, let style):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            guard rect.width >= 2, rect.height >= 2 else { return }
            drawBlurPreview(id: item.id, in: rect, style: style, isDraft: isDraft, context: &context)
        }
    }

    private func drawStep(
        center: CGPoint,
        number: Int,
        item: AnnotationItem,
        in context: inout GraphicsContext
    ) {
        let clampedNumber = min(max(number, 1), 999)
        let radius: CGFloat
        switch item.strokeWidth {
        case .thin: radius = 11.0
        case .medium: radius = 13.5
        case .thick: radius = 16.0
        }

        let isLightFill = (item.color == .white || item.color == .yellow)
        let circleRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )
        let circlePath = Path(ellipseIn: circleRect)

        // Filled circle with subtle depth shadow matching AnnotationRenderer.
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: Color.black.opacity(0.25), radius: 2.5, x: 0, y: 1.5))
            layer.fill(circlePath, with: .color(swiftUIColor(for: item.color)))
        }

        // Crisp 1.5pt contrasting rim.
        let rimColor: Color = isLightFill ? Color.black.opacity(0.28) : Color.white.opacity(0.94)
        context.stroke(
            Path(ellipseIn: circleRect.insetBy(dx: 0.75, dy: 0.75)),
            with: .color(rimColor),
            lineWidth: 1.5
        )

        // Centered bold rounded numeral.
        let label = "\(clampedNumber)"
        let fontScale: CGFloat
        switch label.count {
        case 1: fontScale = 1.15
        case 2: fontScale = 0.96
        default: fontScale = 0.76
        }

        let numeralColor: Color = isLightFill
            ? Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 22.0 / 255.0)
            : .white

        let resolved = context.resolve(
            Text(label)
                .font(.system(size: radius * fontScale, weight: .bold, design: .rounded))
                .foregroundStyle(numeralColor)
        )
        context.draw(resolved, at: center, anchor: .center)
    }

    private func drawText(
        origin: CGPoint,
        content: String,
        fontSize: CGFloat,
        item: AnnotationItem,
        in context: inout GraphicsContext
    ) {
        let sanitized = AnnotationKind.sanitizeText(content)
        guard !sanitized.isEmpty else { return }

        let safeFontSize = fontSize.isFinite ? min(max(fontSize, 10.0), 72.0) : 18.0
        let resolved = context.resolve(
            Text(sanitized)
                .font(.system(size: safeFontSize, weight: .semibold))
                .foregroundStyle(swiftUIColor(for: item.color))
        )
        let textSize = resolved.measure(
            in: CGSize(width: display.logicalSize.width, height: display.logicalSize.height)
        )
        guard textSize.width > 0, textSize.height > 0 else { return }

        let horizontalPadding: CGFloat = 6.0
        let verticalPadding: CGFloat = 3.0
        let cornerRadius: CGFloat = 5.0

        let pillRect = CGRect(
            x: origin.x,
            y: origin.y,
            width: ceil(textSize.width) + horizontalPadding * 2.0,
            height: ceil(textSize.height) + verticalPadding * 2.0
        )

        let backdropColor: Color = (item.color == .black)
            ? Color.white.opacity(0.88)
            : Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 22.0 / 255.0, opacity: 0.78)

        let pillPath = Path(roundedRect: pillRect, cornerRadius: cornerRadius)
        context.fill(pillPath, with: .color(backdropColor))

        context.draw(
            resolved,
            at: CGPoint(x: origin.x + horizontalPadding, y: origin.y + verticalPadding),
            anchor: .topLeading
        )
    }

    private func drawArrow(
        from start: CGPoint,
        to end: CGPoint,
        color: Color,
        lineWidth: CGFloat,
        in context: inout GraphicsContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 1.0 else { return }

        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux

        let headLength = min(max(lineWidth * 3.8, 12.0), length * 0.55)
        let headHalfWidth = headLength * 0.52

        // Pull the shaft back inside the arrowhead base so the tip stays razor sharp.
        let shaftTrim = max(headLength * 0.72, lineWidth * 0.55)
        if length > shaftTrim {
            let shaftEnd = CGPoint(
                x: end.x - ux * shaftTrim,
                y: end.y - uy * shaftTrim
            )
            var shaftPath = Path()
            shaftPath.move(to: start)
            shaftPath.addLine(to: shaftEnd)
            context.stroke(
                shaftPath,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )
        }

        let baseCenter = CGPoint(
            x: end.x - ux * headLength,
            y: end.y - uy * headLength
        )
        let leftWing = CGPoint(
            x: baseCenter.x + px * headHalfWidth,
            y: baseCenter.y + py * headHalfWidth
        )
        let rightWing = CGPoint(
            x: baseCenter.x - px * headHalfWidth,
            y: baseCenter.y - py * headHalfWidth
        )

        var headPath = Path()
        headPath.move(to: end)
        headPath.addLine(to: leftWing)
        headPath.addLine(to: rightWing)
        headPath.closeSubpath()
        context.fill(headPath, with: .color(color))
    }

    private func smoothPath(for points: [CGPoint]) -> Path? {
        guard let first = points.first else { return nil }
        var path = Path()
        path.move(to: first)

        if points.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
            return path
        }

        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        let firstMid = CGPoint(
            x: (first.x + points[1].x) * 0.5,
            y: (first.y + points[1].y) * 0.5
        )
        path.addLine(to: firstMid)

        for index in 1..<(points.count - 1) {
            let current = points[index]
            let next = points[index + 1]
            let midpoint = CGPoint(
                x: (current.x + next.x) * 0.5,
                y: (current.y + next.y) * 0.5
            )
            path.addQuadCurve(to: midpoint, control: current)
        }

        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    private func drawBlurPreview(
        id: UUID,
        in rect: CGRect,
        style: BlurStyle,
        isDraft: Bool,
        context: inout GraphicsContext
    ) {
        let clipPath = Path(roundedRect: rect, cornerRadius: 2)

        switch style {
        case .solid:
            context.fill(clipPath, with: .color(Color(red: 0.063, green: 0.063, blue: 0.071)))

        case .pixelate:
            let tinyMosaic = session.cachedPixelatedPreview(
                for: id,
                rect: rect,
                style: style,
                isDraft: isDraft
            ) {
                makePixelatedPreview(for: rect)
            }
            if let tinyMosaic {
                context.drawLayer { layer in
                    layer.clip(to: clipPath)
                    layer.draw(
                        Image(decorative: tinyMosaic, scale: 1.0).interpolation(.none),
                        in: rect
                    )
                }
            } else {
                context.fill(clipPath, with: .color(Color.gray.opacity(0.6)))
            }

        case .gaussian:
            let pad: CGFloat = 18
            let paddedLogical = rect.insetBy(dx: -pad, dy: -pad).intersection(
                CGRect(origin: .zero, size: display.logicalSize)
            )
            let cropped = session.cachedPixelatedPreview(
                for: id,
                rect: paddedLogical,
                style: style,
                isDraft: isDraft
            ) {
                cropDisplayImage(logicalRect: paddedLogical)
            }
            if let cropped {
                context.drawLayer { layer in
                    layer.clip(to: clipPath)
                    layer.addFilter(.blur(radius: 14))
                    layer.draw(
                        Image(decorative: cropped, scale: display.scaleFactor),
                        in: paddedLogical
                    )
                }
            } else {
                context.fill(clipPath, with: .color(Color.gray.opacity(0.55)))
            }
        }

        if isDraft {
            context.stroke(
                clipPath,
                with: .color(Color.white.opacity(0.8)),
                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
            )
        }
    }

    private func cropDisplayImage(logicalRect: CGRect) -> CGImage? {
        let scale = display.scaleFactor
        let imageBounds = CGRect(x: 0, y: 0, width: display.image.width, height: display.image.height)
        let pixelRect = CGRect(
            x: floor(logicalRect.origin.x * scale),
            y: floor(logicalRect.origin.y * scale),
            width: ceil(logicalRect.size.width * scale),
            height: ceil(logicalRect.size.height * scale)
        ).intersection(imageBounds)

        guard pixelRect.width >= 1, pixelRect.height >= 1 else { return nil }
        return display.image.cropping(to: pixelRect)
    }

    /// Generates a tiny downsampled mosaic tile (~few KB) drawn with `.interpolation(.none)`
    /// for razor-sharp pixelated blocks without allocating full-size upscaled buffers.
    private func makePixelatedPreview(for logicalRect: CGRect) -> CGImage? {
        guard let cropped = cropDisplayImage(logicalRect: logicalRect) else { return nil }

        let blockSize: CGFloat = 16
        let tinyWidth = max(2, Int(round(logicalRect.width / blockSize)))
        let tinyHeight = max(2, Int(round(logicalRect.height / blockSize)))
        let colorSpace: CGColorSpace = {
            if let cs = display.image.colorSpace, cs.model == .rgb {
                return cs
            }
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }()
        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let downContext = CGContext(
            data: nil,
            width: tinyWidth,
            height: tinyHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        downContext.interpolationQuality = .low
        downContext.draw(cropped, in: CGRect(x: 0, y: 0, width: tinyWidth, height: tinyHeight))
        return downContext.makeImage()
    }

    private func swiftUIColor(for color: AnnotationColor) -> Color {
        let c = color.rgba
        return Color(red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }

    // MARK: - Dimmed Backdrop

    private var dimmedBackdrop: some View {
        let cornerRadius = session.presentationStyle.cornerRadius
        return Canvas { context, size in
            var path = Path()
            path.addRect(CGRect(origin: .zero, size: size))
            if let rect = session.selectionRect, rect.width > 0, rect.height > 0 {
                if cornerRadius > 0 {
                    let clampedRadius = min(cornerRadius, min(rect.width, rect.height) * 0.5)
                    path.addRoundedRect(
                        in: rect,
                        cornerSize: CGSize(width: clampedRadius, height: clampedRadius),
                        style: .continuous
                    )
                } else {
                    path.addRect(rect)
                }
            }
            context.fill(
                path,
                with: .color(Color.black.opacity(session.selectionRect == nil ? 0.30 : 0.36)),
                style: FillStyle(eoFill: true)
            )
        }
    }

    // MARK: - Primary Gesture Surface

    private var canvasGestureSurface: some View {
        Color.clear
            .frame(width: display.logicalSize.width, height: display.logicalSize.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    updateCanvasCursor(at: location)
                case .ended:
                    break
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.overlayCoordinateSpace))
                    .onChanged { value in
                        handleCanvasDragChanged(value)
                    }
                    .onEnded { _ in
                        handleCanvasDragEnded()
                    }
            )
    }

    private func handleCanvasDragChanged(_ value: DragGesture.Value) {
        switch session.phase {
        case .selecting:
            if !isDraggingCanvas {
                isDraggingCanvas = true
                session.beginSelection(at: value.startLocation)
            }
            session.updateSelection(to: value.location)

        case .editing:
            // Clicking anywhere on the canvas while inline text is open commits it cleanly.
            if session.isEditingText {
                if !didHandleClickTool {
                    didHandleClickTool = true
                    session.commitTextEdit()
                }
                return
            }

            // Continue an in-progress interaction on an existing annotation (click vs drag).
            if let pending = pendingInteractItem {
                if !isDraggingAnnotation {
                    let dragThreshold: CGFloat = (session.activeTool == .text) ? 4.0 : 3.0
                    if hypot(value.translation.width, value.translation.height) >= dragThreshold {
                        isDraggingAnnotation = true
                        NSCursor.closedHand.set()
                        session.beginMoveAnnotation(pending)
                        session.updateMoveAnnotation(translation: value.translation)
                    }
                } else {
                    session.updateMoveAnnotation(translation: value.translation)
                }
                return
            }

            if didHandleClickTool {
                // Keep updating step position until mouse release so a drag places only one step.
                if session.activeTool == .step {
                    pendingStepLocation = value.location
                }
                return
            }

            switch session.activeTool {
            case .select:
                if isMovingSelection {
                    session.updateMoveSelection(translation: value.translation)
                    return
                }

                if let hit = session.hitTestAnnotation(at: value.startLocation) {
                    let now = CACurrentMediaTime()
                    let isDoubleClick = (lastSelectClickItemID == hit.id) && (now - lastSelectClickTime < 0.38)
                    if isDoubleClick, case .text = hit.kind {
                        lastSelectClickItemID = nil
                        lastSelectClickTime = 0
                        didHandleClickTool = true
                        pendingDoubleClickEditItem = hit
                        return
                    }
                    lastSelectClickItemID = hit.id
                    lastSelectClickTime = now
                    pendingInteractItem = hit
                    session.selectAnnotation(hit.id)
                    return
                }

                lastSelectClickItemID = nil
                session.selectAnnotation(nil)
                guard let rect = session.selectionRect, rect.contains(value.startLocation) else {
                    return
                }
                isMovingSelection = true
                NSCursor.closedHand.set()
                session.beginMoveSelection()
                session.updateMoveSelection(translation: value.translation)

            case .step:
                if let hit = session.hitTestAnnotation(at: value.startLocation), case .step = hit.kind {
                    pendingInteractItem = hit
                    session.selectAnnotation(hit.id)
                    return
                }
                didHandleClickTool = true
                pendingStepLocation = value.startLocation

            case .text:
                if let hit = session.hitTestAnnotation(at: value.startLocation), case .text = hit.kind {
                    pendingInteractItem = hit
                    session.selectAnnotation(hit.id)
                    return
                }
                didHandleClickTool = true
                pendingTextLocation = value.startLocation

            case .rectangle, .arrow, .pen, .highlighter, .blur:
                if !isDraggingCanvas {
                    isDraggingCanvas = true
                    session.beginAnnotation(at: value.startLocation)
                }
                session.updateAnnotation(to: value.location)
            }
        }
    }

    private func handleCanvasDragEnded() {
        switch session.phase {
        case .selecting:
            isDraggingCanvas = false
            session.finishSelection()

        case .editing:
            if isDraggingAnnotation {
                isDraggingAnnotation = false
                pendingInteractItem = nil
                session.finishMoveAnnotation()
                if session.activeTool == .text {
                    NSCursor.iBeam.set()
                } else {
                    NSCursor.openHand.set()
                }
            } else if let pending = pendingInteractItem {
                pendingInteractItem = nil
                // In `.text` mode, a clean click on an existing text label opens it for editing.
                if session.activeTool == .text, case .text = pending.kind {
                    session.beginEditingExistingText(pending)
                }
            }
            if isMovingSelection {
                isMovingSelection = false
                session.finishMoveSelection()
                NSCursor.openHand.set()
            }
            if isDraggingCanvas {
                isDraggingCanvas = false
                session.commitAnnotation()
            }
            if didHandleClickTool {
                didHandleClickTool = false
                if let editItem = pendingDoubleClickEditItem {
                    pendingDoubleClickEditItem = nil
                    session.beginEditingExistingText(editItem)
                } else if let stepLocation = pendingStepLocation {
                    pendingStepLocation = nil
                    session.placeStep(at: stepLocation)
                } else if let textLocation = pendingTextLocation {
                    pendingTextLocation = nil
                    session.beginTextEdit(at: textLocation)
                }
            }
        }
    }

    private func updateCanvasCursor(at location: CGPoint) {
        if activeResizeHandle != nil || activeAnnotationHandle != nil || isDraggingAnnotation { return }
        guard session.phase == .editing else {
            NSCursor.crosshair.set()
            return
        }

        switch session.activeTool {
        case .select:
            if session.hitTestAnnotation(at: location) != nil {
                NSCursor.openHand.set()
            } else if let rect = session.selectionRect, rect.contains(location) {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        case .text:
            NSCursor.iBeam.set()
        case .step:
            if let hit = session.hitTestAnnotation(at: location), case .step = hit.kind {
                NSCursor.openHand.set()
            } else {
                NSCursor.crosshair.set()
            }
        default:
            NSCursor.crosshair.set()
        }
    }

    // MARK: - Selected Annotation Chrome (Outline & Resize Handles)

    @ViewBuilder
    private func annotationSelectionChrome(for item: AnnotationItem) -> some View {
        let bounds = item.boundingRect()
        if bounds.width > 0.5 || bounds.height > 0.5 {
            let padded = bounds.insetBy(dx: -4, dy: -4)
            let accent = Color(red: 0.04, green: 0.52, blue: 1.0)

            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(
                    accent.opacity(0.95),
                    style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])
                )
                .shadow(color: .black.opacity(0.35), radius: 2, x: 0, y: 0)
                .frame(width: max(padded.width, 8), height: max(padded.height, 8))
                .position(x: padded.midX, y: padded.midY)
                .allowsHitTesting(false)

            ForEach(item.interactiveHandles) { handle in
                if let pos = item.position(for: handle) {
                    annotationHandleView(for: item, handle: handle, at: pos)
                }
            }
        }
    }

    private func annotationHandleView(
        for item: AnnotationItem,
        handle: AnnotationHandle,
        at position: CGPoint
    ) -> some View {
        let accent = Color(red: 0.04, green: 0.52, blue: 1.0)

        // Attach `.onHover` and `.gesture` strictly to the 20x20 hitbox BEFORE `.offset`.
        return ZStack {
            Color.clear
                .frame(width: 20, height: 20)
                .contentShape(Circle())

            Circle()
                .fill(Color.white)
                .overlay {
                    Circle()
                        .strokeBorder(accent, lineWidth: 1.8)
                }
                .shadow(color: .black.opacity(0.32), radius: 2.5, x: 0, y: 1)
                .frame(width: 9, height: 9)
        }
        .frame(width: 20, height: 20)
        .contentShape(Circle())
        .onHover { hovering in
            if hovering {
                NSCursor.crosshair.set()
            } else if activeAnnotationHandle == nil {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.overlayCoordinateSpace))
                .onChanged { value in
                    if activeAnnotationHandle == nil {
                        activeAnnotationHandle = handle
                        session.beginResizeAnnotation(item)
                    }
                    session.updateResizeAnnotation(handle: handle, to: value.location)
                }
                .onEnded { _ in
                    activeAnnotationHandle = nil
                    session.finishResizeAnnotation()
                }
        )
        .offset(x: position.x - 10, y: position.y - 10)
    }

    // MARK: - Inline Floating Frosted-Glass Text Editor

    private func inlineTextEditor(for edit: OverlaySession.ActiveTextEdit) -> some View {
        let isDarkText = edit.color == .black
        let maxFieldWidth = min(420.0, max(180.0, display.logicalSize.width - 64.0))
        let clampedX = min(max(edit.origin.x, 12.0), max(12.0, display.logicalSize.width - 210.0))
        let clampedY = min(max(edit.origin.y, 12.0), max(12.0, display.logicalSize.height - 52.0))

        let textBinding = Binding<String>(
            get: { session.activeTextEdit?.text ?? "" },
            set: { newValue in
                guard session.activeTextEdit != nil else { return }
                var bounded = newValue
                if bounded.unicodeScalars.count > AnnotationKind.maxTextScalarCount {
                    bounded = String(bounded.unicodeScalars.prefix(AnnotationKind.maxTextScalarCount))
                }
                if bounded.count > AnnotationKind.maxTextLength {
                    bounded = String(bounded.prefix(AnnotationKind.maxTextLength))
                }
                session.activeTextEdit?.text = bounded
            }
        )

        return HStack(spacing: 6) {
            // Drag grip lets users reposition the text box even while typing.
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isDarkText ? Color.black.opacity(0.42) : Color.white.opacity(0.48))
                .frame(width: 14, height: 22)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside {
                        NSCursor.openHand.set()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.overlayCoordinateSpace))
                        .onChanged { value in
                            if !session.isInteracting {
                                session.isInteracting = true
                                session.beginMoveActiveTextEdit()
                                NSCursor.closedHand.set()
                            }
                            session.updateMoveActiveTextEdit(translation: value.translation)
                        }
                        .onEnded { _ in
                            session.isInteracting = false
                            session.finishMoveActiveTextEdit()
                            NSCursor.openHand.set()
                        }
                )

            InlineAnnotationTextField(
                text: textBinding,
                color: edit.color,
                fontSize: edit.fontSize,
                maxWidth: maxFieldWidth,
                focusToken: edit.id,
                onCommit: { session.commitTextEdit() },
                onCancel: { session.cancelTextEdit() }
            )

            Text("↵")
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(isDarkText ? Color.black.opacity(0.45) : Color.white.opacity(0.55))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isDarkText ? Color.black.opacity(0.08) : Color.white.opacity(0.14))
                }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isDarkText ? Color.white.opacity(0.76) : Color.black.opacity(0.52))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isDarkText ? Color.black.opacity(0.22) : Color.white.opacity(0.32),
                            lineWidth: 1
                        )
                }
        }
        .shadow(color: .black.opacity(0.28), radius: 10, x: 0, y: 4)
        .environment(\.colorScheme, isDarkText ? .light : .dark)
        .onHover { inside in
            if inside {
                NSCursor.iBeam.set()
            }
        }
        // Use layout padding (not `.offset`) so the underlying AppKit `NSTextField`
        // receives its true frame coordinates for exact click & cursor hit-testing.
        .padding(.leading, clampedX)
        .padding(.top, clampedY)
    }

    // MARK: - Selection Chrome (Border, Dimensions Badge, 8 Handles)

    @ViewBuilder
    private func selectionChrome(for rect: CGRect) -> some View {
        let cornerRadius = min(
            session.presentationStyle.cornerRadius,
            min(rect.width, rect.height) * 0.5
        )

        // Crisp 1pt hairline border (matches curved corners live when Presentation Style is active)
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(Color.white.opacity(0.95), lineWidth: 1)
            .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 0)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)

        // Sleek frosted-glass dimensions badge
        dimensionsBadge(for: rect)
            .position(dimensionsBadgePosition(for: rect))
            .allowsHitTesting(false)

        // 8 minimal circular white resize handles (active once selection is finished)
        if session.phase == .editing {
            ForEach(OverlaySession.ResizeHandle.allCases) { handle in
                resizeHandleView(handle: handle, in: rect)
            }
        }
    }

    private func dimensionsBadge(for rect: CGRect) -> some View {
        Text("\(Int(round(rect.width))) × \(Int(round(rect.height)))")
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.32))
                    }
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                    }
            }
            .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 2)
            .environment(\.colorScheme, .dark)
    }

    private func dimensionsBadgePosition(for rect: CGRect) -> CGPoint {
        let badgeHalfWidth: CGFloat = 44
        let badgeHalfHeight: CGFloat = 11
        let x = min(
            max(rect.minX + badgeHalfWidth, badgeHalfWidth + 8),
            display.logicalSize.width - badgeHalfWidth - 8
        )
        let y: CGFloat
        if rect.minY >= 34 {
            y = rect.minY - badgeHalfHeight - 7
        } else {
            y = rect.minY + badgeHalfHeight + 8
        }
        return CGPoint(x: x, y: y)
    }

    private func resizeHandleView(handle: OverlaySession.ResizeHandle, in rect: CGRect) -> some View {
        let position = session.handlePosition(for: handle, in: rect)

        // IMPORTANT: Attach `.onHover` and `.gesture` strictly to the 22x22 handle hitbox
        // BEFORE positioning via `.offset`, so handles never steal drags from the canvas.
        return ZStack {
            Color.clear
                .frame(width: 22, height: 22)
                .contentShape(Circle())

            Circle()
                .fill(Color.white)
                .overlay {
                    Circle()
                        .strokeBorder(Color.black.opacity(0.35), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.28), radius: 2.5, x: 0, y: 1)
                .frame(width: 9, height: 9)
        }
        .frame(width: 22, height: 22)
        .contentShape(Circle())
        .onHover { hovering in
            if hovering {
                cursor(for: handle).set()
            } else if activeResizeHandle == nil {
                if session.activeTool == .select {
                    NSCursor.arrow.set()
                } else {
                    NSCursor.crosshair.set()
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.overlayCoordinateSpace))
                .onChanged { value in
                    if activeResizeHandle == nil {
                        activeResizeHandle = handle
                        session.beginResize(handle: handle)
                    }
                    session.updateResize(handle: handle, translation: value.translation)
                }
                .onEnded { _ in
                    activeResizeHandle = nil
                    session.finishResize()
                }
        )
        .offset(x: position.x - 11, y: position.y - 11)
    }

    private func cursor(for handle: OverlaySession.ResizeHandle) -> NSCursor {
        switch handle {
        case .left, .right:
            return .resizeLeftRight
        case .top, .bottom:
            return .resizeUpDown
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            return .crosshair
        }
    }

    // MARK: - Initial Hint Pill

    private var initialHintPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "viewfinder")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))

            Text("Arrastra para seleccionar · ↵ pantalla completa · Esc cancelar")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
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
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Intelligent Floating Toolbar Positioning

    private func toolbarCenter(for rect: CGRect) -> CGPoint {
        let margin: CGFloat = 14
        let gap: CGFloat = 12
        let halfW = toolbarSize.width / 2
        let halfH = toolbarSize.height / 2

        let clampedX: CGFloat
        if toolbarSize.width + margin * 2 >= display.logicalSize.width {
            clampedX = display.logicalSize.width / 2
        } else {
            clampedX = min(
                max(rect.midX, margin + halfW),
                display.logicalSize.width - margin - halfW
            )
        }

        let belowY = rect.maxY + gap + halfH
        let aboveY = rect.minY - gap - halfH

        let y: CGFloat
        if belowY + halfH + margin <= display.logicalSize.height {
            // Prefer cleanly below the selection
            y = belowY
        } else if aboveY - halfH - margin >= 0 {
            // Flip above when near the bottom edge
            y = aboveY
        } else {
            // Tuck neatly inside near the bottom if selection spans full height
            let bottomBound = min(rect.maxY, display.logicalSize.height)
            y = max(halfH + margin, bottomBound - halfH - 16)
        }

        return CGPoint(x: clampedX, y: y)
    }
}
