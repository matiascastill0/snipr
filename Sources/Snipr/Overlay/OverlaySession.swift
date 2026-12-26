import SniprCore
import CoreGraphics
import Foundation
import Observation

/// Interactive state machine for a single screenshot capture & annotation session.
///
/// All coordinates are stored in **top-left logical points** relative to `displaySize`,
/// matching both SwiftUI's coordinate system and `AnnotationRendering`.
@MainActor
@Observable
final class OverlaySession {
    enum Phase: Equatable {
        case selecting
        case editing
    }

    enum ResizeHandle: CaseIterable, Identifiable, Equatable {
        case topLeft
        case top
        case topRight
        case right
        case bottomRight
        case bottom
        case bottomLeft
        case left

        var id: Self { self }
    }

    struct ActiveTextEdit: Equatable {
        var origin: CGPoint
        var text: String
        var color: AnnotationColor
        var fontSize: CGFloat
    }

    let displaySize: CGSize

    var phase: Phase = .selecting
    var selectionRect: CGRect?
    var activeTool: AnnotationTool = .rectangle
    var activeColor: AnnotationColor = .red {
        didSet {
            if activeTextEdit != nil {
                activeTextEdit?.color = activeColor
            }
        }
    }
    var activeStrokeWidth: StrokeWidth = .medium {
        didSet {
            if activeTextEdit != nil {
                activeTextEdit?.fontSize = Self.fontSize(for: activeStrokeWidth)
            }
        }
    }
    var blurStyle: BlurStyle
    var presentationStyle: PresentationStyle
    var selectedExportFormat: ExportFormat

    var history = AnnotationHistory()
    var draftAnnotation: AnnotationItem?
    var activeTextEdit: ActiveTextEdit?
    var isInteracting: Bool = false

    var isEditingText: Bool {
        activeTextEdit != nil
    }

    /// Computes the next sequential step badge number from committed history so undoing
    /// step N naturally makes the next placed step N again.
    var nextStepNumber: Int {
        let maxExisting = history.items.compactMap { item -> Int? in
            if case .step(_, let number) = item.kind {
                return number
            }
            return nil
        }.max() ?? 0
        return maxExisting + 1
    }

    // Transient drag anchors & blur preview cache (not needed for view diffing).
    @ObservationIgnored private var selectionAnchor: CGPoint?
    @ObservationIgnored private var resizeStartRect: CGRect?
    @ObservationIgnored private var moveStartRect: CGRect?
    @ObservationIgnored private var blurPreviewCache: [UUID: (rect: CGRect, style: BlurStyle, image: CGImage)] = [:]

    private static let minimumSelectionDimension: CGFloat = 16
    private static let minimumPointStepSquared: CGFloat = 2.25 // 1.5 pt

    init(displaySize: CGSize, preferences: CapturePreferences) {
        self.displaySize = displaySize
        self.blurStyle = preferences.blurStyle
        self.presentationStyle = preferences.presentationStyle
        self.selectedExportFormat = preferences.defaultFormat
    }

    /// Crop rectangle to export. Falls back to the full display if the user triggers
    /// copy/save immediately without dragging a selection box.
    var exportCropRect: CGRect {
        if let rect = selectionRect, rect.width >= 2, rect.height >= 2 {
            return rect
        }
        return CGRect(origin: .zero, size: displaySize)
    }

    /// All annotations currently visible on the live canvas, including the in-progress stroke.
    var visibleAnnotations: [AnnotationItem] {
        if let draft = draftAnnotation {
            return history.items + [draft]
        }
        return history.items
    }

    // MARK: - Tool Selection

    func selectTool(_ tool: AnnotationTool) {
        if isEditingText {
            commitTextEdit()
        }
        activeTool = tool
    }

    func cyclePresentationStyle() {
        presentationStyle = presentationStyle.nextStyle
    }

    func undo() {
        if history.undo() {
            pruneBlurPreviewCache()
        }
    }

    func redo() {
        history.redo()
    }

    // MARK: - Numbered Steps & Inline Text

    func placeStep(at point: CGPoint) {
        let clamped = clamp(point)
        let item = AnnotationItem(
            kind: .step(center: clamped, number: nextStepNumber),
            color: activeColor,
            strokeWidth: activeStrokeWidth
        )
        history.push(item)
    }

    func beginTextEdit(at point: CGPoint) {
        if isEditingText {
            commitTextEdit()
        }
        activeTextEdit = ActiveTextEdit(
            origin: clamp(point),
            text: "",
            color: activeColor,
            fontSize: Self.fontSize(for: activeStrokeWidth)
        )
    }

    func commitTextEdit() {
        guard let edit = activeTextEdit else { return }
        activeTextEdit = nil

        let sanitized = AnnotationKind.sanitizeText(edit.text)
        guard !sanitized.isEmpty else { return }

        let item = AnnotationItem(
            kind: .text(origin: edit.origin, content: sanitized, fontSize: edit.fontSize),
            color: edit.color,
            strokeWidth: activeStrokeWidth
        )
        history.push(item)
    }

    func cancelTextEdit() {
        activeTextEdit = nil
    }

    private static func fontSize(for strokeWidth: StrokeWidth) -> CGFloat {
        switch strokeWidth {
        case .thin: return 14
        case .medium: return 18
        case .thick: return 24
        }
    }

    // MARK: - Initial Region Selection

    func beginSelection(at point: CGPoint) {
        let clamped = clamp(point)
        selectionAnchor = clamped
        selectionRect = CGRect(origin: clamped, size: .zero)
        isInteracting = true
    }

    func updateSelection(to point: CGPoint) {
        let clamped = clamp(point)
        let anchor = selectionAnchor ?? clamped
        selectionAnchor = anchor
        selectionRect = AnnotationKind.normalizedRect(from: anchor, to: clamped)
    }

    func finishSelection() {
        selectionAnchor = nil
        isInteracting = false

        guard let rect = selectionRect,
              rect.width >= Self.minimumSelectionDimension,
              rect.height >= Self.minimumSelectionDimension
        else {
            selectionRect = nil
            phase = .selecting
            return
        }

        selectionRect = clampRectToDisplay(rect)
        phase = .editing
    }

    // MARK: - Resizing Selection Handles

    func beginResize(handle: ResizeHandle) {
        guard let rect = selectionRect else { return }
        resizeStartRect = rect
        isInteracting = true
    }

    func updateResize(handle: ResizeHandle, translation: CGSize) {
        guard let initial = resizeStartRect else { return }

        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY
        let minDim = Self.minimumSelectionDimension

        switch handle {
        case .topLeft:
            minX = clampValue(initial.minX + translation.width, min: 0, max: maxX - minDim)
            minY = clampValue(initial.minY + translation.height, min: 0, max: maxY - minDim)
        case .top:
            minY = clampValue(initial.minY + translation.height, min: 0, max: maxY - minDim)
        case .topRight:
            maxX = clampValue(initial.maxX + translation.width, min: minX + minDim, max: displaySize.width)
            minY = clampValue(initial.minY + translation.height, min: 0, max: maxY - minDim)
        case .right:
            maxX = clampValue(initial.maxX + translation.width, min: minX + minDim, max: displaySize.width)
        case .bottomRight:
            maxX = clampValue(initial.maxX + translation.width, min: minX + minDim, max: displaySize.width)
            maxY = clampValue(initial.maxY + translation.height, min: minY + minDim, max: displaySize.height)
        case .bottom:
            maxY = clampValue(initial.maxY + translation.height, min: minY + minDim, max: displaySize.height)
        case .bottomLeft:
            minX = clampValue(initial.minX + translation.width, min: 0, max: maxX - minDim)
            maxY = clampValue(initial.maxY + translation.height, min: minY + minDim, max: displaySize.height)
        case .left:
            minX = clampValue(initial.minX + translation.width, min: 0, max: maxX - minDim)
        }

        selectionRect = CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }

    func finishResize() {
        resizeStartRect = nil
        isInteracting = false
    }

    // MARK: - Moving Selection (when `.select` tool is active)

    func beginMoveSelection() {
        guard let rect = selectionRect else { return }
        moveStartRect = rect
        isInteracting = true
    }

    func updateMoveSelection(translation: CGSize) {
        guard let initial = moveStartRect else { return }
        let maxOriginX = max(0, displaySize.width - initial.width)
        let maxOriginY = max(0, displaySize.height - initial.height)
        let newX = clampValue(initial.origin.x + translation.width, min: 0, max: maxOriginX)
        let newY = clampValue(initial.origin.y + translation.height, min: 0, max: maxOriginY)
        selectionRect = CGRect(origin: CGPoint(x: newX, y: newY), size: initial.size)
    }

    func finishMoveSelection() {
        moveStartRect = nil
        isInteracting = false
    }

    // MARK: - Drawing Annotations

    func beginAnnotation(at point: CGPoint) {
        guard activeTool != .select, activeTool != .step, activeTool != .text else { return }
        let start = clamp(point)
        isInteracting = true

        let kind: AnnotationKind
        switch activeTool {
        case .select, .step, .text:
            return
        case .rectangle:
            kind = .rectangle(origin: start, end: start)
        case .arrow:
            kind = .arrow(start: start, end: start)
        case .pen:
            kind = .pen(points: [start])
        case .highlighter:
            kind = .highlighter(points: [start])
        case .blur:
            kind = .blur(origin: start, end: start, style: blurStyle)
        }

        draftAnnotation = AnnotationItem(
            kind: kind,
            color: activeColor,
            strokeWidth: activeStrokeWidth
        )
    }

    func updateAnnotation(to point: CGPoint) {
        guard var draft = draftAnnotation else { return }
        let current = clamp(point)

        switch draft.kind {
        case .rectangle(let origin, _):
            draft.kind = .rectangle(origin: origin, end: current)
        case .arrow(let start, _):
            draft.kind = .arrow(start: start, end: current)
        case .pen(var points):
            guard shouldAppend(current, to: points) else { return }
            points.append(current)
            draft.kind = .pen(points: points)
        case .highlighter(var points):
            guard shouldAppend(current, to: points) else { return }
            points.append(current)
            draft.kind = .highlighter(points: points)
        case .blur(let origin, _, let style):
            draft.kind = .blur(origin: origin, end: current, style: style)
        case .step, .text:
            return
        }

        draftAnnotation = draft
    }

    func commitAnnotation() {
        isInteracting = false
        guard var draft = draftAnnotation else { return }
        draftAnnotation = nil

        // Simplify freehand strokes with Ramer-Douglas-Peucker (O(n log n)) to cut point
        // count by ~70-85% with zero perceptual loss for faster Canvas & export rendering.
        switch draft.kind {
        case .pen(let points):
            draft.kind = .pen(points: StrokeSimplifier.simplify(points, epsilon: 0.8))
        case .highlighter(let points):
            draft.kind = .highlighter(points: StrokeSimplifier.simplify(points, epsilon: 0.8))
        default:
            break
        }

        if isMeaningful(draft.kind) {
            history.push(draft)
            pruneBlurPreviewCache()
        }
    }

    private func pruneBlurPreviewCache() {
        guard !blurPreviewCache.isEmpty else { return }
        let liveIDs = Set(history.items.map(\.id))
        blurPreviewCache = blurPreviewCache.filter { liveIDs.contains($0.key) }
    }

    // MARK: - Geometry Helpers

    func handlePosition(for handle: ResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft:     return CGPoint(x: rect.minX, y: rect.minY)
        case .top:         return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight:    return CGPoint(x: rect.maxX, y: rect.minY)
        case .right:       return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom:      return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft:  return CGPoint(x: rect.minX, y: rect.maxY)
        case .left:        return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: clampValue(point.x, min: 0, max: displaySize.width),
            y: clampValue(point.y, min: 0, max: displaySize.height)
        )
    }

    private func clampRectToDisplay(_ rect: CGRect) -> CGRect {
        let minX = clampValue(rect.minX, min: 0, max: displaySize.width)
        let minY = clampValue(rect.minY, min: 0, max: displaySize.height)
        let maxX = clampValue(rect.maxX, min: minX, max: displaySize.width)
        let maxY = clampValue(rect.maxY, min: minY, max: displaySize.height)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Returns a cached pixelated preview `CGImage` for committed blur annotations
    /// to avoid per-frame `CGContext` allocations during 120fps canvas redraws.
    func cachedPixelatedPreview(
        for id: UUID,
        rect: CGRect,
        style: BlurStyle,
        isDraft: Bool,
        builder: () -> CGImage?
    ) -> CGImage? {
        if isDraft {
            return builder()
        }
        if let entry = blurPreviewCache[id], entry.rect == rect, entry.style == style {
            return entry.image
        }
        guard let built = builder() else { return nil }
        blurPreviewCache[id] = (rect, style, built)
        return built
    }

    private func clampValue(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        guard lower <= upper else { return lower }
        return Swift.min(Swift.max(value, lower), upper)
    }

    private func shouldAppend(_ point: CGPoint, to existing: [CGPoint]) -> Bool {
        guard let last = existing.last else { return true }
        let dx = point.x - last.x
        let dy = point.y - last.y
        return (dx * dx + dy * dy) >= Self.minimumPointStepSquared
    }

    private func isMeaningful(_ kind: AnnotationKind) -> Bool {
        switch kind {
        case .rectangle(let origin, let end), .blur(let origin, let end, _):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            return rect.width >= 3 || rect.height >= 3
        case .arrow(let start, let end):
            let dx = end.x - start.x
            let dy = end.y - start.y
            return (dx * dx + dy * dy) >= 16 // >= 4pt length
        case .pen(let points), .highlighter(let points):
            return points.count >= 2
        case .step:
            return true
        case .text(_, let content, _):
            return !AnnotationKind.sanitizeText(content).isEmpty
        }
    }
}
