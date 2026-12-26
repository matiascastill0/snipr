import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Interactive handle identifiers for resizing or re-aiming a selected annotation.
public enum AnnotationHandle: CaseIterable, Identifiable, Equatable, Sendable {
    case topLeft
    case topRight
    case bottomRight
    case bottomLeft
    case start
    case end

    public var id: Self { self }
}

/// Pure geometry, hit-testing, translation, and resizing operations for `AnnotationItem`.
///
/// All coordinates are in **top-left logical points** relative to the captured display size.
public extension AnnotationItem {
    /// Logical badge radius matching both `SelectionAndCanvasView` and `AnnotationRenderer`.
    var stepRadius: CGFloat {
        switch strokeWidth {
        case .thin: return 11.0
        case .medium: return 13.5
        case .thick: return 16.0
        }
    }

    /// Returns the interactive handles available when this annotation is selected.
    var interactiveHandles: [AnnotationHandle] {
        switch kind {
        case .rectangle, .blur:
            return [.topLeft, .topRight, .bottomRight, .bottomLeft]
        case .arrow:
            return [.start, .end]
        case .pen, .highlighter, .step, .text:
            return []
        }
    }

    /// Returns the logical position of an interactive resize/endpoint handle.
    func position(for handle: AnnotationHandle) -> CGPoint? {
        switch kind {
        case .rectangle(let origin, let end), .blur(let origin, let end, _):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            switch handle {
            case .topLeft:     return CGPoint(x: rect.minX, y: rect.minY)
            case .topRight:    return CGPoint(x: rect.maxX, y: rect.minY)
            case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
            case .bottomLeft:  return CGPoint(x: rect.minX, y: rect.maxY)
            case .start, .end: return nil
            }

        case .arrow(let start, let end):
            switch handle {
            case .start: return start
            case .end:   return end
            default:     return nil
            }

        case .pen, .highlighter, .step, .text:
            return nil
        }
    }

    /// Tight visual bounding rectangle in top-left logical points.
    func boundingRect() -> CGRect {
        switch kind {
        case .rectangle(let origin, let end), .blur(let origin, let end, _):
            return AnnotationKind.normalizedRect(from: origin, to: end)

        case .arrow(let start, let end):
            let rect = AnnotationKind.normalizedRect(from: start, to: end)
            let pad = max(strokeWidth.pointWidth * 1.5, 6.0)
            return rect.insetBy(dx: -pad, dy: -pad)

        case .pen(let points), .highlighter(let points):
            let finite = points.filter { $0.x.isFinite && $0.y.isFinite }
            guard let first = finite.first else { return .zero }
            var minX = first.x, maxX = first.x
            var minY = first.y, maxY = first.y
            for p in finite.dropFirst() {
                minX = min(minX, p.x)
                maxX = max(maxX, p.x)
                minY = min(minY, p.y)
                maxY = max(maxY, p.y)
            }
            let halfStroke: CGFloat = {
                if case .highlighter = kind {
                    return strokeWidth.pointWidth * 1.8
                }
                return strokeWidth.pointWidth * 0.5
            }()
            return CGRect(
                x: minX - halfStroke,
                y: minY - halfStroke,
                width: (maxX - minX) + halfStroke * 2,
                height: (maxY - minY) + halfStroke * 2
            )

        case .step(let center, _):
            let r = stepRadius
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)

        case .text(let origin, let content, let fontSize):
            return Self.measureTextPillRect(origin: origin, content: content, fontSize: fontSize)
        }
    }

    /// Returns `true` when `point` hits this annotation within `tolerance` logical points.
    ///
    /// Unfilled rectangles hit on their 4 border edges so users can effortlessly click
    /// text or arrows placed *inside* a box without the outer rectangle stealing the click.
    func hitTest(_ point: CGPoint, tolerance: CGFloat = 9.0) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }

        switch kind {
        case .rectangle(let origin, let end):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            let hitTol = max(tolerance, strokeWidth.pointWidth * 0.5 + 6.0)
            // Small rectangles are easier to grab anywhere inside.
            if min(rect.width, rect.height) <= 28.0 {
                return rect.insetBy(dx: -hitTol, dy: -hitTol).contains(point)
            }
            let outer = rect.insetBy(dx: -hitTol, dy: -hitTol)
            guard outer.contains(point) else { return false }
            let inner = rect.insetBy(dx: hitTol, dy: hitTol)
            return !inner.contains(point)

        case .blur(let origin, let end, _):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            return rect.insetBy(dx: -4.0, dy: -4.0).contains(point)

        case .arrow(let start, let end):
            let hitTol = max(tolerance, strokeWidth.pointWidth * 0.5 + 7.0)
            return Self.distanceFromPoint(point, toSegment: (start, end)) <= hitTol

        case .pen(let points):
            let hitTol = max(tolerance, strokeWidth.pointWidth * 0.5 + 6.0)
            return Self.hitsPolyline(point, points: points, tolerance: hitTol)

        case .highlighter(let points):
            let hitTol = max(tolerance, strokeWidth.pointWidth * 1.8 + 4.0)
            return Self.hitsPolyline(point, points: points, tolerance: hitTol)

        case .step(let center, _):
            let dx = point.x - center.x
            let dy = point.y - center.y
            let r = stepRadius + 6.0
            return (dx * dx + dy * dy) <= (r * r)

        case .text(let origin, let content, let fontSize):
            let rect = Self.measureTextPillRect(origin: origin, content: content, fontSize: fontSize)
            guard !rect.isEmpty else { return false }
            return rect.insetBy(dx: -5.0, dy: -5.0).contains(point)
        }
    }

    /// Returns a copy of this annotation translated by `delta`, clamped cleanly within
    /// `bounds` without distorting its shape or aspect ratio.
    func translated(by delta: CGSize, within bounds: CGSize) -> AnnotationItem {
        guard delta.width.isFinite, delta.height.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0
        else {
            return self
        }

        let currentRect = boundingRect()
        let minDX = -currentRect.minX
        let maxDX = max(minDX, bounds.width - currentRect.maxX)
        let minDY = -currentRect.minY
        let maxDY = max(minDY, bounds.height - currentRect.maxY)

        let dx = min(max(delta.width, minDX), maxDX)
        let dy = min(max(delta.height, minDY), maxDY)

        func shift(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: min(max(p.x + dx, 0), bounds.width),
                y: min(max(p.y + dy, 0), bounds.height)
            )
        }

        var copy = self
        switch kind {
        case .rectangle(let origin, let end):
            copy.kind = .rectangle(origin: shift(origin), end: shift(end))
        case .arrow(let start, let end):
            copy.kind = .arrow(start: shift(start), end: shift(end))
        case .pen(let points):
            copy.kind = .pen(points: points.map(shift))
        case .highlighter(let points):
            copy.kind = .highlighter(points: points.map(shift))
        case .step(let center, let number):
            copy.kind = .step(center: shift(center), number: number)
        case .text(let origin, let content, let fontSize):
            copy.kind = .text(origin: shift(origin), content: content, fontSize: fontSize)
        case .blur(let origin, let end, let style):
            copy.kind = .blur(origin: shift(origin), end: shift(end), style: style)
        }
        return copy
    }

    /// Returns a copy of this annotation with `handle` moved to `point`, clamped within `bounds`.
    func resized(handle: AnnotationHandle, to rawPoint: CGPoint, within bounds: CGSize) -> AnnotationItem {
        guard rawPoint.x.isFinite, rawPoint.y.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0
        else {
            return self
        }

        let point = CGPoint(
            x: min(max(rawPoint.x, 0), bounds.width),
            y: min(max(rawPoint.y, 0), bounds.height)
        )
        let minDim: CGFloat = 8.0

        var copy = self
        switch kind {
        case .rectangle(let origin, let end):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            let updated = Self.resizeRect(rect, handle: handle, to: point, minDim: minDim)
            copy.kind = .rectangle(
                origin: CGPoint(x: updated.minX, y: updated.minY),
                end: CGPoint(x: updated.maxX, y: updated.maxY)
            )

        case .blur(let origin, let end, let style):
            let rect = AnnotationKind.normalizedRect(from: origin, to: end)
            let updated = Self.resizeRect(rect, handle: handle, to: point, minDim: minDim)
            copy.kind = .blur(
                origin: CGPoint(x: updated.minX, y: updated.minY),
                end: CGPoint(x: updated.maxX, y: updated.maxY),
                style: style
            )

        case .arrow(let start, let end):
            switch handle {
            case .start:
                if hypot(end.x - point.x, end.y - point.y) >= 4.0 {
                    copy.kind = .arrow(start: point, end: end)
                }
            case .end:
                if hypot(point.x - start.x, point.y - start.y) >= 4.0 {
                    copy.kind = .arrow(start: start, end: point)
                }
            default:
                break
            }

        case .pen, .highlighter, .step, .text:
            break
        }
        return copy
    }

    /// Finds the topmost annotation in Z-order (last drawn first) hit by `point`.
    static func hitTestTopmost(
        at point: CGPoint,
        in items: [AnnotationItem],
        excluding excludedID: UUID? = nil,
        tolerance: CGFloat = 9.0
    ) -> AnnotationItem? {
        for item in items.reversed() {
            if item.id == excludedID { continue }
            if item.hitTest(point, tolerance: tolerance) {
                return item
            }
        }
        return nil
    }

    /// Exact CoreText pill bounds matching `AnnotationRenderer.drawText`.
    static func measureTextPillRect(origin: CGPoint, content: String, fontSize: CGFloat) -> CGRect {
        let sanitized = AnnotationKind.sanitizeText(content)
        guard !sanitized.isEmpty, origin.x.isFinite, origin.y.isFinite else {
            return .zero
        }

        let safeFontSize = fontSize.isFinite ? min(max(fontSize, 10.0), 72.0) : 18.0
        let font = NSFont.systemFont(ofSize: safeFontSize, weight: .semibold) as CTFont
        let attributes: [CFString: Any] = [kCTFontAttributeName: font]
        guard let attributed = CFAttributedStringCreate(
            kCFAllocatorDefault,
            sanitized as CFString,
            attributes as CFDictionary
        ) else {
            return CGRect(x: origin.x, y: origin.y, width: 60, height: safeFontSize + 10)
        }

        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let typographicWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        guard typographicWidth.isFinite, typographicWidth > 0, (ascent + descent) > 0 else {
            return .zero
        }

        let horizontalPadding: CGFloat = 6.0
        let verticalPadding: CGFloat = 3.0
        return CGRect(
            x: origin.x,
            y: origin.y,
            width: ceil(typographicWidth) + horizontalPadding * 2.0,
            height: ceil(ascent + descent) + verticalPadding * 2.0
        )
    }

    // MARK: - Private Geometry Helpers

    private static func resizeRect(
        _ rect: CGRect,
        handle: AnnotationHandle,
        to point: CGPoint,
        minDim: CGFloat
    ) -> CGRect {
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY

        switch handle {
        case .topLeft:
            minX = min(point.x, maxX - minDim)
            minY = min(point.y, maxY - minDim)
        case .topRight:
            maxX = max(point.x, minX + minDim)
            minY = min(point.y, maxY - minDim)
        case .bottomRight:
            maxX = max(point.x, minX + minDim)
            maxY = max(point.y, minY + minDim)
        case .bottomLeft:
            minX = min(point.x, maxX - minDim)
            maxY = max(point.y, minY + minDim)
        case .start, .end:
            break
        }

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func hitsPolyline(_ point: CGPoint, points: [CGPoint], tolerance: CGFloat) -> Bool {
        let finite = points.filter { $0.x.isFinite && $0.y.isFinite }
        guard let first = finite.first else { return false }
        if finite.count == 1 {
            return hypot(point.x - first.x, point.y - first.y) <= tolerance
        }
        for i in 0..<(finite.count - 1) {
            if distanceFromPoint(point, toSegment: (finite[i], finite[i + 1])) <= tolerance {
                return true
            }
        }
        return false
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegment seg: (CGPoint, CGPoint)) -> CGFloat {
        let a = seg.0
        let b = seg.1
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lengthSquared = abx * abx + aby * aby
        guard lengthSquared > 1e-6 else {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = min(max(((p.x - a.x) * abx + (p.y - a.y) * aby) / lengthSquared, 0.0), 1.0)
        let projX = a.x + t * abx
        let projY = a.y + t * aby
        return hypot(p.x - projX, p.y - projY)
    }
}
