import CoreGraphics
import Testing
@testable import SniprCore

@Suite("StrokeSimplifier")
struct StrokeSimplifierTests {

    @Test("Collinear 200-point stroke simplifies down to exactly 2 endpoints")
    func collinearStrokeReducesToEndpoints() {
        let points = (0..<200).map { CGPoint(x: CGFloat($0) * 1.5, y: CGFloat($0) * 0.75) }
        let simplified = StrokeSimplifier.simplify(points, epsilon: 0.8)

        #expect(simplified.count == 2)
        #expect(simplified.first == points.first)
        #expect(simplified.last == points.last)
    }

    @Test("Sharp L-shaped corner is preserved accurately while flat legs are collapsed")
    func sharpCornerIsPreserved() {
        var points: [CGPoint] = []
        for x in 0...50 {
            points.append(CGPoint(x: CGFloat(x), y: 0))
        }
        for y in 1...50 {
            points.append(CGPoint(x: 50, y: CGFloat(y)))
        }

        let simplified = StrokeSimplifier.simplify(points, epsilon: 0.8)
        #expect(simplified == [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 50)])
    }

    @Test("Large 5,000-point smooth wave simplifies by >75% iteratively without stack overflow and drops NaNs")
    func largeSmoothStrokeReducesDramaticallyAndFiltersNonFinite() {
        var points = (0..<5_000).map { i -> CGPoint in
            let t = CGFloat(i) * 0.01
            return CGPoint(x: t * 20.0, y: sin(t) * 40.0)
        }
        points.insert(CGPoint(x: CGFloat.nan, y: 10), at: 500)
        points.insert(CGPoint(x: 10, y: CGFloat.infinity), at: 1_500)

        let simplified = StrokeSimplifier.simplify(points, epsilon: 0.8)
        #expect(simplified.count < 1_000)
        #expect(simplified.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(simplified.first == points.first)
        #expect(simplified.last == points.last)
    }
}
