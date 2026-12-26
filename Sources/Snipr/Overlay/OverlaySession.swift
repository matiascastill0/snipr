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
        var id: UUID = UUID()
        var editingItemID: UUID?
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
            guard !isSyncingSelectionStyle else { return }
            if activeTextEdit != nil {
                activeTextEdit?.color = activeColor
            } else {
                applyStyleToSelectedAnnotation { item in
                    item.color = activeColor
                }
            }
        }
    }
    var activeStrokeWidth: StrokeWidth = .medium {
        didSet {
            guard !isSyncingSelectionStyle else { return }
            if activeTextEdit != nil {
                activeTextEdit?.fontSize = Self.fontSize(for: activeStrokeWidth)
            } else {
                applyStyleToSelectedAnnotation { item in
                    item.strokeWidth = activeStrokeWidth
                    if case .text(let origin, let content, _) = item.kind {
                        item.kind = .text(
                            origin: origin,
                            content: content,
                            fontSize: Self.fontSize(for: activeStrokeWidth)
                        )
                    }
                }
            }
        }
    }
    var blurStyle: BlurStyle {
        didSet {
            guard !isSyncingSelectionStyle else { return }
            applyStyleToSelectedAnnotation { item in
                if case .blur(let origin, let end, _) = item.kind {
                    item.kind = .blur(origin: origin, end: end, style: blurStyle)
                }
            }
        }
    }
    var presentationStyle: PresentationStyle
    var selectedExportFormat: ExportFormat

    var history = AnnotationHistory()
    var draftAnnotation: AnnotationItem?
    /// Live 120fps preview of an existing annotation while being dragged or resized.
    var editingAnnotation: AnnotationItem?
    var selectedAnnotationID: UUID?
    var activeTextEdit: ActiveTextEdit?
    var isInteracting: Bool = false

    var isEditingText: Bool {
        activeTextEdit != nil
    }

    /// Returns the currently selected annotation (preferring its live dragged/resized copy).
    var selectedAnnotation: AnnotationItem? {
        guard let id = selectedAnnotationID else { return nil }
        if let editing = editingAnnotation, editing.id == id {
            return editing
        }
        return history.items.first { $0.id == id }
    }

    /// True when the toolbar should display the blur style picker (either blur tool is active
    /// or the currently selected annotation is a `.blur`).
    var shouldShowBlurStylePicker: Bool {
        if activeTool == .blur { return true }
        if let selected = selectedAnnotation, case .blur = selected.kind {
            return true
        }
        return false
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
    @ObservationIgnored private var manipulateStartItem: AnnotationItem?
    @ObservationIgnored private var textDragStartOrigin: CGPoint?
    @ObservationIgnored private var isSyncingSelectionStyle = false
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
        var result = history.items
        if let editing = editingAnnotation,
           let idx = result.firstIndex(where: { $0.id == editing.id })
        {
            result[idx] = editing
        }
        if let draft = draftAnnotation {
            result.append(draft)
        }
        return result
    }

    // MARK: - Tool Selection & History

    func selectTool(_ tool: AnnotationTool) {
        if isEditingText {
            commitTextEdit()
        }
        if tool != .select {
            selectedAnnotationID = nil
        }
        activeTool = tool
    }

    func cyclePresentationStyle() {
        presentationStyle = presentationStyle.nextStyle
    }

    func undo() {
        if history.undo() {
            reconcileSelectionWithHistory()
            pruneBlurPreviewCache()
        }
    }

    func redo() {
        if history.redo() {
            reconcileSelectionWithHistory()
            pruneBlurPreviewCache()
        }
    }

    // MARK: - Selecting, Moving, Resizing & Deleting Existing Annotations

    func hitTestAnnotation(at point: CGPoint) -> AnnotationItem? {
        AnnotationItem.hitTestTopmost(
            at: point,
            in: history.items,
            excluding: activeTextEdit?.editingItemID
        )
    }

    func selectAnnotation(_ id: UUID?) {
        selectedAnnotationID = id
        guard let id, let item = history.items.first(where: { $0.id == id }) else {
            return
        }
        syncToolbarStyle(from: item)
    }

    func beginMoveAnnotation(_ item: AnnotationItem) {
        selectAnnotation(item.id)
        manipulateStartItem = item
        editingAnnotation = item
        isInteracting = true
    }

    func updateMoveAnnotation(translation: CGSize) {
        guard let start = manipulateStartItem else { return }
        editingAnnotation = start.translated(by: translation, within: displaySize)
    }

    func finishMoveAnnotation() {
        isInteracting = false
        let original = manipulateStartItem
        let moved = editingAnnotation
        manipulateStartItem = nil
        editingAnnotation = nil

        if let original, let moved, moved != original {
            history.update(moved)
            pruneBlurPreviewCache()
        }
    }

    func beginResizeAnnotation(_ item: AnnotationItem) {
        selectAnnotation(item.id)
        manipulateStartItem = item
        editingAnnotation = item
        isInteracting = true
    }

    func updateResizeAnnotation(handle: AnnotationHandle, to point: CGPoint) {
        guard let start = manipulateStartItem else { return }
        editingAnnotation = start.resized(handle: handle, to: point, within: displaySize)
    }

    func finishResizeAnnotation() {
        isInteracting = false
        let original = manipulateStartItem
        let resized = editingAnnotation
        manipulateStartItem = nil
        editingAnnotation = nil

        if let original, let resized, resized != original {
            history.update(resized)
            pruneBlurPreviewCache()
        }
    }

    @discardableResult
    func deleteSelectedAnnotation() -> Bool {
        guard let id = selectedAnnotationID else { return false }
        selectedAnnotationID = nil
        editingAnnotation = nil
        manipulateStartItem = nil
        guard history.remove(id: id) != nil else { return false }
        pruneBlurPreviewCache()
        return true
    }

    @discardableResult
    func nudgeSelectedAnnotation(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let current = selectedAnnotation else { return false }
        let nudged = current.translated(by: CGSize(width: dx, height: dy), within: displaySize)
        guard nudged != current else { return false }
        history.update(nudged)
        pruneBlurPreviewCache()
        return true
    }

    // MARK: - Numbered Steps & Inline Text

    func placeStep(at point: CGPoint) {
        selectedAnnotationID = nil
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
        selectedAnnotationID = nil
        activeTextEdit = ActiveTextEdit(
            editingItemID: nil,
            origin: clamp(point),
            text: "",
            color: activeColor,
            fontSize: Self.fontSize(for: activeStrokeWidth)
        )
    }

    /// Re-opens an existing `.text` annotation in the inline editor so the user can edit
    /// its content, color, size, or position without retyping it from scratch.
    func beginEditingExistingText(_ item: AnnotationItem) {
        guard case .text(let origin, let content, let fontSize) = item.kind else { return }
        if isEditingText {
            commitTextEdit()
        }
        selectedAnnotationID = nil
        syncToolbarStyle(from: item)
        activeTextEdit = ActiveTextEdit(
            editingItemID: item.id,
            origin: origin,
            text: content,
            color: item.color,
            fontSize: fontSize
        )
    }

    func beginMoveActiveTextEdit() {
        textDragStartOrigin = activeTextEdit?.origin
    }

    func updateMoveActiveTextEdit(translation: CGSize) {
        guard let start = textDragStartOrigin, activeTextEdit != nil else { return }
        let next = CGPoint(
            x: clampValue(start.x + translation.width, min: 12, max: max(12, displaySize.width - 140)),
            y: clampValue(start.y + translation.height, min: 12, max: max(12, displaySize.height - 48))
        )
        activeTextEdit?.origin = next
    }

    func finishMoveActiveTextEdit() {
        textDragStartOrigin = nil
    }

    func commitTextEdit() {
        guard let edit = activeTextEdit else { return }
        activeTextEdit = nil
        textDragStartOrigin = nil

        let sanitized = AnnotationKind.sanitizeText(edit.text)

        if let existingID = edit.editingItemID {
            if sanitized.isEmpty {
                history.remove(id: existingID)
                if selectedAnnotationID == existingID {
                    selectedAnnotationID = nil
                }
            } else {
                let updated = AnnotationItem(
                    id: existingID,
                    kind: .text(origin: edit.origin, content: sanitized, fontSize: edit.fontSize),
                    color: edit.color,
                    strokeWidth: Self.strokeWidth(forFontSize: edit.fontSize)
                )
                history.update(updated)
            }
            return
        }

        guard !sanitized.isEmpty else { return }

        let item = AnnotationItem(
            kind: .text(origin: edit.origin, content: sanitized, fontSize: edit.fontSize),
            color: edit.color,
            strokeWidth: Self.strokeWidth(forFontSize: edit.fontSize)
        )
        history.push(item)
    }

    func cancelTextEdit() {
        activeTextEdit = nil
        textDragStartOrigin = nil
    }

    private static func fontSize(for strokeWidth: StrokeWidth) -> CGFloat {
        switch strokeWidth {
        case .thin: return 14
        case .medium: return 18
        case .thick: return 24
        }
    }

    private static func strokeWidth(forFontSize fontSize: CGFloat) -> StrokeWidth {
        if fontSize <= 15 { return .thin }
        if fontSize >= 22 { return .thick }
        return .medium
    }

    private func syncToolbarStyle(from item: AnnotationItem) {
        isSyncingSelectionStyle = true
        defer { isSyncingSelectionStyle = false }
        activeColor = item.color
        if case .text(_, _, let fontSize) = item.kind {
            activeStrokeWidth = Self.strokeWidth(forFontSize: fontSize)
        } else {
            activeStrokeWidth = item.strokeWidth
        }
        if case .blur(_, _, let style) = item.kind {
            blurStyle = style
        }
    }

    private func applyStyleToSelectedAnnotation(_ mutate: (inout AnnotationItem) -> Void) {
        guard var current = selectedAnnotation else { return }
        let before = current
        mutate(&current)
        guard current != before else { return }
        history.update(current)
        pruneBlurPreviewCache()
    }

    private func reconcileSelectionWithHistory() {
        guard let id = selectedAnnotationID else { return }
        if let item = history.items.first(where: { $0.id == id }) {
            syncToolbarStyle(from: item)
        } else {
            selectedAnnotationID = nil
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

    // MARK: - Moving Selection (when `.select` tool is active on empty space)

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
        selectedAnnotationID = nil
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
