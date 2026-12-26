import CoreGraphics
import Testing
@testable import SniprCore

@Suite("AnnotationGeometry")
struct AnnotationGeometryTests {

    private let displaySize = CGSize(width: 800, height: 600)

    @Test("Rectangle hit-testing hits borders and leaves large hollow interior open")
    func rectangleHitTestBorderVsInterior() {
        let rectItem = AnnotationItem(
            kind: .rectangle(origin: CGPoint(x: 100, y: 100), end: CGPoint(x: 300, y: 260)),
            color: .red,
            strokeWidth: .medium
        )

        // Points on the 4 edges hit.
        #expect(rectItem.hitTest(CGPoint(x: 200, y: 100)))
        #expect(rectItem.hitTest(CGPoint(x: 300, y: 180)))
        #expect(rectItem.hitTest(CGPoint(x: 200, y: 260)))
        #expect(rectItem.hitTest(CGPoint(x: 100, y: 180)))

        // Deep hollow center does not steal clicks from text placed inside the box.
        #expect(!rectItem.hitTest(CGPoint(x: 200, y: 180)))

        // Far outside does not hit.
        #expect(!rectItem.hitTest(CGPoint(x: 450, y: 450)))
    }

    @Test("Text pill hit-testing and translation clamp cleanly within display")
    func textHitTestAndTranslation() {
        let textItem = AnnotationItem(
            kind: .text(origin: CGPoint(x: 120, y: 140), content: "Error en login", fontSize: 18),
            color: .yellow,
            strokeWidth: .medium
        )

        let bounds = textItem.boundingRect()
        #expect(bounds.width > 40)
        #expect(bounds.height > 18)
        #expect(textItem.hitTest(CGPoint(x: bounds.midX, y: bounds.midY)))
        #expect(!textItem.hitTest(CGPoint(x: bounds.maxX + 40, y: bounds.maxY + 40)))

        let moved = textItem.translated(by: CGSize(width: 100, height: 50), within: displaySize)
        if case .text(let origin, let content, let fontSize) = moved.kind {
            #expect(abs(origin.x - 220) < 0.01)
            #expect(abs(origin.y - 190) < 0.01)
            #expect(content == "Error en login")
            #expect(fontSize == 18)
        } else {
            Issue.record("Expected .text kind after translation")
        }

        // Translating past display bounds clamps cleanly without going negative or offscreen.
        let clamped = textItem.translated(by: CGSize(width: -500, height: 1000), within: displaySize)
        let clampedBounds = clamped.boundingRect()
        #expect(clampedBounds.minX >= 0)
        #expect(clampedBounds.maxY <= displaySize.height + 0.01)
    }

    @Test("Arrow hit-testing, endpoint resizing, and non-finite guards")
    func arrowHitTestAndResize() {
        let arrow = AnnotationItem(
            kind: .arrow(start: CGPoint(x: 50, y: 50), end: CGPoint(x: 250, y: 150)),
            color: .blue,
            strokeWidth: .medium
        )

        // Midpoint along shaft hits.
        #expect(arrow.hitTest(CGPoint(x: 150, y: 100)))
        // Far perpendicular point misses.
        #expect(!arrow.hitTest(CGPoint(x: 150, y: 180)))

        // Resize end handle.
        let aimed = arrow.resized(handle: .end, to: CGPoint(x: 400, y: 300), within: displaySize)
        if case .arrow(let start, let end) = aimed.kind {
            #expect(start == CGPoint(x: 50, y: 50))
            #expect(end == CGPoint(x: 400, y: 300))
        } else {
            Issue.record("Expected .arrow kind")
        }

        // Non-finite translation or resize point is a safe no-op.
        let nanDelta = arrow.translated(by: CGSize(width: CGFloat.nan, height: 10), within: displaySize)
        #expect(nanDelta == arrow)
        let infResize = arrow.resized(handle: .start, to: CGPoint(x: CGFloat.infinity, y: 0), within: displaySize)
        #expect(infResize == arrow)
    }

    @Test("Topmost hit-testing prefers last-drawn annotation and supports exclusion")
    func topmostZOrderAndExclusion() {
        let lower = AnnotationItem(
            kind: .blur(origin: CGPoint(x: 100, y: 100), end: CGPoint(x: 240, y: 200), style: .solid),
            color: .black,
            strokeWidth: .medium
        )
        let upper = AnnotationItem(
            kind: .step(center: CGPoint(x: 170, y: 150), number: 1),
            color: .red,
            strokeWidth: .medium
        )

        let hitTop = AnnotationItem.hitTestTopmost(at: CGPoint(x: 170, y: 150), in: [lower, upper])
        #expect(hitTop?.id == upper.id)

        let hitExcludingUpper = AnnotationItem.hitTestTopmost(
            at: CGPoint(x: 170, y: 150),
            in: [lower, upper],
            excluding: upper.id
        )
        #expect(hitExcludingUpper?.id == lower.id)
    }

    @Test("Rectangle and blur corner resizing preserves minimum dimensions")
    func rectCornerResizeMinimumDimensions() {
        let box = AnnotationItem(
            kind: .rectangle(origin: CGPoint(x: 100, y: 100), end: CGPoint(x: 200, y: 200)),
            color: .green,
            strokeWidth: .thin
        )

        let resized = box.resized(handle: .bottomRight, to: CGPoint(x: 280, y: 260), within: displaySize)
        let rect = resized.boundingRect()
        #expect(abs(rect.minX - 100) < 0.01)
        #expect(abs(rect.minY - 100) < 0.01)
        #expect(abs(rect.maxX - 280) < 0.01)
        #expect(abs(rect.maxY - 260) < 0.01)

        // Pulling topLeft past bottomRight clamps cleanly to minimum 8pt size.
        let clamped = box.resized(handle: .topLeft, to: CGPoint(x: 350, y: 350), within: displaySize)
        let minRect = clamped.boundingRect()
        #expect(minRect.width >= 8.0 - 0.01)
        #expect(minRect.height >= 8.0 - 0.01)
    }
}
