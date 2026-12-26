import CoreGraphics
import Foundation
import Testing
@testable import SniprCore

@Suite("AnnotationRenderer")
struct AnnotationRendererTests {

    private struct RGBA: Equatable {
        let r: UInt8
        let g: UInt8
        let b: UInt8
        let a: UInt8
    }

    private let displaySize = CGSize(width: 200, height: 200)
    private let renderer = AnnotationRenderer()

    // MARK: - Synthetic Retina Fixture Helpers

    /// Creates a 400x400px (2x Retina for 200x200pt display) RGBA8 image with four distinct quadrants
    /// in **top-left** pixel coordinates:
    /// - Top-left    (0..<200,   0..<200): 10x10px black & white checkerboard (ideal for blur tests)
    /// - Top-right   (200..<400, 0..<200): solid dark navy (20, 40, 80)
    /// - Bottom-left (0..<200,   200..<400): solid light gray (220, 220, 220)
    /// - Bottom-right(200..<400, 200..<400): solid dark gray (60, 60, 60)
    private func makeRetinaTestImage() throws -> CGImage {
        let width = 400
        let height = 400
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let rgba: RGBA
                if x < 200 && y < 200 {
                    let isWhite = ((x / 10) + (y / 10)) % 2 == 0
                    rgba = isWhite
                        ? RGBA(r: 255, g: 255, b: 255, a: 255)
                        : RGBA(r: 0, g: 0, b: 0, a: 255)
                } else if x >= 200 && y < 200 {
                    rgba = RGBA(r: 20, g: 40, b: 80, a: 255)
                } else if x < 200 && y >= 200 {
                    rgba = RGBA(r: 220, g: 220, b: 220, a: 255)
                } else {
                    rgba = RGBA(r: 60, g: 60, b: 60, a: 255)
                }
                pixels[offset] = rgba.r
                pixels[offset + 1] = rgba.g
                pixels[offset + 2] = rgba.b
                pixels[offset + 3] = rgba.a
            }
        }

        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue

        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    /// Reads the RGBA pixel at **top-left** pixel coordinates `(x, y)` of a `CGImage`.
    private func pixel(in image: CGImage, x: Int, y: Int) throws -> RGBA {
        try #require(x >= 0 && x < image.width && y >= 0 && y < image.height)

        let width = image.width
        let height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue

        let drew: Bool = buffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            // Row 0 of CoreGraphics bitmap memory is the top edge of the drawn CGImage.
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drew)

        let offset = (y * width + x) * 4
        return RGBA(
            r: buffer[offset],
            g: buffer[offset + 1],
            b: buffer[offset + 2],
            a: buffer[offset + 3]
        )
    }

    // MARK: - Cropping Tests

    @Test("Cropping produces exact 2x Retina pixel dimensions and preserves orientation")
    func cropProducesExactRetinaPixelDimensionsAndPreservesOrientation() throws {
        let base = try makeRetinaTestImage()

        // Crop 100x80 logical points -> must produce 200x160 pixels at 2x Retina.
        let cropRect = CGRect(x: 25, y: 30, width: 100, height: 80)
        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: cropRect,
            annotations: []
        )

        #expect(output.width == 200)
        #expect(output.height == 160)

        // Full-display render must preserve top-right navy vs bottom-left light gray orientation.
        let full = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: []
        )
        #expect(try pixel(in: full, x: 300, y: 100) == RGBA(r: 20, g: 40, b: 80, a: 255))
        #expect(try pixel(in: full, x: 100, y: 300) == RGBA(r: 220, g: 220, b: 220, a: 255))
        #expect(try pixel(in: full, x: 300, y: 300) == RGBA(r: 60, g: 60, b: 60, a: 255))
    }

    @Test("Invalid or out-of-bounds crop rectangles throw RenderError.invalidCropRect")
    func invalidCropRectThrows() throws {
        let base = try makeRetinaTestImage()

        do {
            _ = try renderer.render(
                baseImage: base,
                displaySize: displaySize,
                cropRect: .zero,
                annotations: []
            )
            Issue.record("Expected RenderError.invalidCropRect for zero rect")
        } catch RenderError.invalidCropRect {
            // Expected
        }

        do {
            _ = try renderer.render(
                baseImage: base,
                displaySize: displaySize,
                cropRect: CGRect(x: 500, y: 500, width: 50, height: 50),
                annotations: []
            )
            Issue.record("Expected RenderError.invalidCropRect for out-of-bounds rect")
        } catch RenderError.invalidCropRect {
            // Expected
        }
    }

    @Test("Partially out-of-bounds crop rect clamps safely inside display bounds")
    func cropClampsPartiallyOutOfBoundsRect() throws {
        let base = try makeRetinaTestImage()

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(x: -20, y: -10, width: 120, height: 110),
            annotations: []
        )

        // Clamped logical rect is (0, 0, 100, 100) -> 200x200px.
        #expect(output.width == 200)
        #expect(output.height == 200)
    }

    // MARK: - Vector Annotation Flattening & Coordinate Tests

    @Test("Red rectangle flattens border pixels at exact top-left coordinates without Y-flip")
    func redRectangleFlattensBorderPixelsAtTopLeftCoordinates() throws {
        let base = try makeRetinaTestImage()
        let redRect = AnnotationItem(
            kind: .rectangle(
                origin: CGPoint(x: 110, y: 10),
                end: CGPoint(x: 190, y: 90)
            ),
            color: .red,
            strokeWidth: .thick
        )

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [redRect]
        )

        // Top border center is logical (150, 10) -> pixel (300, 20). Must be strongly red.
        let topEdgePixel = try pixel(in: output, x: 300, y: 20)
        #expect(topEdgePixel.r > 220)
        #expect(topEdgePixel.g < 90)
        #expect(topEdgePixel.b < 80)

        // Left border center is logical (110, 50) -> pixel (220, 100). Must be strongly red.
        let leftEdgePixel = try pixel(in: output, x: 220, y: 100)
        #expect(leftEdgePixel.r > 220)
        #expect(leftEdgePixel.b < 80)

        // Interior center (150, 50) -> pixel (300, 100) remains untouched dark navy.
        #expect(try pixel(in: output, x: 300, y: 100) == RGBA(r: 20, g: 40, b: 80, a: 255))

        // Y-mirrored pixel (300, 380) in bottom-right must remain untouched dark gray (no Y-flip!).
        #expect(try pixel(in: output, x: 300, y: 380) == RGBA(r: 60, g: 60, b: 60, a: 255))
    }

    @Test("Arrow, pen, pen dot, and translucent highlighter render at expected top-left coordinates")
    func arrowPenAndHighlighterRenderAtExpectedTopLeftCoordinates() throws {
        let base = try makeRetinaTestImage()

        // 1. Horizontal green arrow in top-right quadrant: logical (110, 20) -> (180, 20)
        let arrow = AnnotationItem(
            kind: .arrow(start: CGPoint(x: 110, y: 20), end: CGPoint(x: 180, y: 20)),
            color: .green,
            strokeWidth: .medium
        )

        // 2. Multi-point blue pen curve in top-right quadrant around y = 50
        let pen = AnnotationItem(
            kind: .pen(points: [
                CGPoint(x: 115, y: 50),
                CGPoint(x: 145, y: 50),
                CGPoint(x: 175, y: 50)
            ]),
            color: .blue,
            strokeWidth: .thick
        )

        // 3. Single-point white pen dot at logical (120, 75) -> pixel (240, 150)
        let penDot = AnnotationItem(
            kind: .pen(points: [CGPoint(x: 120, y: 75)]),
            color: .white,
            strokeWidth: .thick
        )

        // 4. Translucent yellow highlighter along y = 85 in top-right navy quadrant
        let highlighter = AnnotationItem(
            kind: .highlighter(points: [
                CGPoint(x: 140, y: 85),
                CGPoint(x: 185, y: 85)
            ]),
            color: .yellow,
            strokeWidth: .medium
        )

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [arrow, pen, penDot, highlighter]
        )

        // Arrow shaft at logical (130, 20) -> pixel (260, 40) must be green.
        let shaftPixel = try pixel(in: output, x: 260, y: 40)
        #expect(shaftPixel.g > 170)
        #expect(shaftPixel.r < 80)

        // Arrowhead body just behind tip at logical (175, 20) -> pixel (350, 40) must be green.
        let headPixel = try pixel(in: output, x: 350, y: 40)
        #expect(headPixel.g > 170)

        // Just past arrow tip at logical (184, 20) -> pixel (368, 40) must remain navy (no protrusion!).
        #expect(try pixel(in: output, x: 368, y: 40) == RGBA(r: 20, g: 40, b: 80, a: 255))

        // Pen stroke at logical (145, 50) -> pixel (290, 100) must be blue.
        let penPixel = try pixel(in: output, x: 290, y: 100)
        #expect(penPixel.b > 220)
        #expect(penPixel.r < 40)

        // Single-point pen dot at logical (120, 75) -> pixel (240, 150) must be white.
        #expect(try pixel(in: output, x: 240, y: 150) == RGBA(r: 255, g: 255, b: 255, a: 255))

        // Highlighter at logical (160, 85) -> pixel (320, 170) blends 0.36 yellow over (20, 40, 80) navy.
        let hiPixel = try pixel(in: output, x: 320, y: 170)
        #expect(hiPixel.r > 80)
        #expect(hiPixel.r < 160)
        #expect(hiPixel.g > 90)
        #expect(hiPixel.b > 35)

        // Y-mirrored pixels in bottom-right quadrant must remain untouched dark gray (no Y-flip!).
        #expect(try pixel(in: output, x: 260, y: 360) == RGBA(r: 60, g: 60, b: 60, a: 255))
        #expect(try pixel(in: output, x: 290, y: 300) == RGBA(r: 60, g: 60, b: 60, a: 255))
        #expect(try pixel(in: output, x: 320, y: 230) == RGBA(r: 60, g: 60, b: 60, a: 255))
    }

    // MARK: - Blur / Pixelate Censorship Tests

    @Test("Gaussian blur modifies pixels strictly inside top-left region and leaves outside untouched")
    func gaussianBlurModifiesInsideAndPreservesOutside() throws {
        try assertBlurBehavior(style: .gaussian)
    }

    @Test("Pixelate blur modifies pixels strictly inside top-left region and leaves outside untouched")
    func pixelateBlurModifiesInsideAndPreservesOutside() throws {
        try assertBlurBehavior(style: .pixelate)
    }

    private func assertBlurBehavior(style: BlurStyle) throws {
        let base = try makeRetinaTestImage()

        // Blur logical (20, 20)...(80, 80) -> pixels (40, 40)...(160, 160) inside top-left checkerboard.
        let blurItem = AnnotationItem(
            kind: .blur(
                origin: CGPoint(x: 20, y: 20),
                end: CGPoint(x: 80, y: 80),
                style: style
            )
        )

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [blurItem]
        )

        var changedInsideCount = 0
        for y in stride(from: 50, through: 150, by: 5) {
            for x in stride(from: 50, through: 150, by: 5) {
                let before = try pixel(in: base, x: x, y: y)
                let after = try pixel(in: output, x: x, y: y)
                if before != after {
                    changedInsideCount += 1
                }
            }
        }
        #expect(changedInsideCount > 50)

        // Pixels outside the blur rect (including Y-mirrored bottom-left!) must be byte-identical.
        let outsidePoints = [
            (5, 5),     // top-left corner outside blur
            (15, 15),   // black checker square outside blur
            (185, 185), // bottom-right of checkerboard quadrant outside blur
            (100, 300), // Y-mirrored region in bottom-left quadrant
            (300, 100)  // top-right navy quadrant
        ]
        for (x, y) in outsidePoints {
            #expect(try pixel(in: output, x: x, y: y) == pixel(in: base, x: x, y: y))
        }
    }

    @Test("Blur with non-zero crop origin lands in exact crop-local pixel coordinates")
    func blurWithOffsetCropRectLandsInExactCropLocalCoordinates() throws {
        let base = try makeRetinaTestImage()

        // Crop logical (10, 10, 100, 100) -> 200x200px output.
        // Blur logical (30, 30)...(70, 70) -> crop-local logical (20, 20)...(60, 60) -> pixels (40, 40)...(120, 120).
        let cropRect = CGRect(x: 10, y: 10, width: 100, height: 100)
        let blurItem = AnnotationItem(
            kind: .blur(
                origin: CGPoint(x: 30, y: 30),
                end: CGPoint(x: 70, y: 70),
                style: .gaussian
            )
        )

        let unblurred = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: cropRect,
            annotations: []
        )
        let blurred = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: cropRect,
            annotations: [blurItem]
        )

        // Inside crop-local blur rect (80, 80) -> Gaussian blur blends black/white checker into mid-gray.
        let insidePixel = try pixel(in: blurred, x: 80, y: 80)
        #expect(insidePixel.r > 40 && insidePixel.r < 215)

        // Outside crop-local blur rect at top-left (10, 10) and bottom-right (180, 180) must be identical.
        #expect(try pixel(in: blurred, x: 10, y: 10) == pixel(in: unblurred, x: 10, y: 10))
        #expect(try pixel(in: blurred, x: 180, y: 180) == pixel(in: unblurred, x: 180, y: 180))
    }

    @Test("Solid redaction fills every interior pixel uniformly and leaves outside byte-identical")
    func solidRedactionIsUniformAndIrreversible() throws {
        let base = try makeRetinaTestImage()

        // Logical (20, 20)...(80, 80) -> pixels (40, 40)...(160, 160)
        let solidItem = AnnotationItem(
            kind: .blur(
                origin: CGPoint(x: 20, y: 20),
                end: CGPoint(x: 80, y: 80),
                style: .solid
            )
        )

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [solidItem]
        )

        // Every pixel inside the solid redaction rectangle must be uniform matte obsidian (#101012).
        let expectedFill = try pixel(in: output, x: 40, y: 40)
        #expect(expectedFill.r <= 25 && expectedFill.g <= 25 && expectedFill.b <= 25)
        for y in stride(from: 40, to: 160, by: 7) {
            for x in stride(from: 40, to: 160, by: 7) {
                #expect(try pixel(in: output, x: x, y: y) == expectedFill)
            }
        }

        // Pixels immediately outside must remain byte-identical (no antialiased edge bleed).
        #expect(try pixel(in: output, x: 39, y: 40) == pixel(in: base, x: 39, y: 40))
        #expect(try pixel(in: output, x: 160, y: 159) == pixel(in: base, x: 160, y: 159))
    }

    @Test("Non-finite displaySize or cropRect values throw RenderError.invalidCropRect safely")
    func nonFiniteInputsThrowSafely() throws {
        let base = try makeRetinaTestImage()

        #expect(throws: RenderError.self) {
            _ = try renderer.render(
                baseImage: base,
                displaySize: CGSize(width: CGFloat.infinity, height: 200),
                cropRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                annotations: []
            )
        }

        #expect(throws: RenderError.self) {
            _ = try renderer.render(
                baseImage: base,
                displaySize: displaySize,
                cropRect: CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100),
                annotations: []
            )
        }
    }

    @Test("Releasing cached Metal CIContext allows clean subsequent blur renders")
    func releaseCachedResourcesReinitializesCleanly() throws {
        let base = try makeRetinaTestImage()
        let blurItem = AnnotationItem(
            kind: .blur(origin: CGPoint(x: 20, y: 20), end: CGPoint(x: 70, y: 70), style: .pixelate)
        )

        let first = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [blurItem]
        )
        renderer.releaseCachedResources()

        let second = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [blurItem]
        )

        #expect(first.width == second.width)
        #expect(first.height == second.height)
        #expect(try pixel(in: first, x: 80, y: 80) == pixel(in: second, x: 80, y: 80))
    }

    // MARK: - Step Badge & Text Annotation Tests (v1.1)

    @Test("Step badge renders colored circle and contrasting numeral at exact top-left coordinates without Y-flip")
    func stepBadgeRendersCircleAndContrastingNumeralAtTopLeftCoordinates() throws {
        let base = try makeRetinaTestImage()

        // Red badge #1 in top-right dark-navy quadrant at logical (140, 40) -> pixel (280, 80), radius 16pt (32px).
        let redStep = AnnotationItem(
            kind: .step(center: CGPoint(x: 140, y: 40), number: 1),
            color: .red,
            strokeWidth: .thick
        )

        // Yellow badge #88 in top-right quadrant at logical (175, 70) -> pixel (350, 140), radius 13.5pt (27px).
        let yellowStep = AnnotationItem(
            kind: .step(center: CGPoint(x: 175, y: 70), number: 88),
            color: .yellow,
            strokeWidth: .medium
        )

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [redStep, yellowStep]
        )

        // Inside the red badge circle away from the centered "1" stroke (logical (128, 40) -> pixel (256, 80)): red fill.
        let redFillPixel = try pixel(in: output, x: 256, y: 80)
        #expect(redFillPixel.r > 220)
        #expect(redFillPixel.g < 90)
        #expect(redFillPixel.b < 80)

        // Near the center of the red badge (pixels 270...290, 68...92), white numeral pixels must exist.
        var whiteNumeralPixels = 0
        for y in 68...92 {
            for x in 270...290 {
                let p = try pixel(in: output, x: x, y: y)
                if p.r > 235 && p.g > 235 && p.b > 235 {
                    whiteNumeralPixels += 1
                }
            }
        }
        #expect(whiteNumeralPixels > 25)

        // Inside the yellow badge near center (pixels 334...366, 128...152), dark obsidian numeral pixels must exist.
        var darkNumeralPixels = 0
        var yellowFillPixels = 0
        for y in 128...152 {
            for x in 334...366 {
                let p = try pixel(in: output, x: x, y: y)
                if p.r < 50 && p.g < 50 && p.b < 55 {
                    darkNumeralPixels += 1
                } else if p.r > 220 && p.g > 180 && p.b < 40 {
                    yellowFillPixels += 1
                }
            }
        }
        #expect(darkNumeralPixels > 30)
        #expect(yellowFillPixels > 40)

        // Y-mirrored position in bottom-right quadrant (pixel 280, 320) must remain untouched dark gray (no Y-flip!).
        #expect(try pixel(in: output, x: 280, y: 320) == RGBA(r: 60, g: 60, b: 60, a: 255))
    }

    @Test("Text annotation renders backdrop pill and glyphs at exact top-left coordinates without Y-flip")
    func textAnnotationRendersBackdropAndGlyphsAtTopLeftCoordinates() throws {
        let base = try makeRetinaTestImage()

        // White text on dark-navy top-right quadrant at logical (110, 20) -> pixel (220, 40).
        let textItem = AnnotationItem(
            kind: .text(origin: CGPoint(x: 110, y: 20), content: "HELLO", fontSize: 18),
            color: .white,
            strokeWidth: .medium
        )

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [textItem]
        )

        // Top-left padding area of the matte obsidian backdrop pill (logical (112, 22) -> pixel (224, 44)):
        // blended dark obsidian over (20, 40, 80) navy -> significantly darker blue channel (< 40).
        let pillCornerPixel = try pixel(in: output, x: 224, y: 44)
        #expect(pillCornerPixel.b < 40)
        #expect(pillCornerPixel.r < 35)

        // Inside the glyph band (logical x: 116...175, y: 23...45 -> pixels x: 232...350, y: 46...90),
        // crisp bright white text pixels must be rendered.
        var brightTextPixels = 0
        for y in stride(from: 46, through: 90, by: 2) {
            for x in stride(from: 232, through: 350, by: 2) {
                let p = try pixel(in: output, x: x, y: y)
                if p.r > 220 && p.g > 220 && p.b > 220 {
                    brightTextPixels += 1
                }
            }
        }
        #expect(brightTextPixels > 40)

        // Y-mirrored location in bottom-right quadrant (pixel 260, 340) must remain untouched dark gray (no Y-flip!).
        #expect(try pixel(in: output, x: 260, y: 340) == RGBA(r: 60, g: 60, b: 60, a: 255))
    }

    @Test("Text sanitization strips control chars, caps at 240 chars, and skips empty text cleanly")
    func textSanitizationAndEmptyTextNoOp() throws {
        // Control characters (NUL, bell, newline, DEL) are stripped while preserving spaces.
        let dirty = "\u{0000}\u{0007}  Hello\nWorld\u{007F}  "
        #expect(AnnotationKind.sanitizeText(dirty) == "HelloWorld")

        // Overlong strings are safely capped to AnnotationKind.maxTextLength (240).
        let huge = String(repeating: "A", count: 500)
        #expect(AnnotationKind.sanitizeText(huge).count == AnnotationKind.maxTextLength)

        // Empty / control-only text must be a safe no-op leaving pixels byte-identical.
        let base = try makeRetinaTestImage()
        let emptyText = AnnotationItem(
            kind: .text(origin: CGPoint(x: 115, y: 25), content: "   \n\t\u{0000}  ", fontSize: 20),
            color: .white
        )
        let rendered = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(origin: .zero, size: displaySize),
            annotations: [emptyText]
        )

        #expect(try pixel(in: rendered, x: 240, y: 60) == pixel(in: base, x: 240, y: 60))
        #expect(try pixel(in: rendered, x: 300, y: 100) == pixel(in: base, x: 300, y: 100))
    }

    @Test("Text sanitization strips Bidi spoofing, C1 controls, and caps Zalgo combining scalars")
    func sanitizeTextNeutralizesBidiAndZalgo() {
        let bidiAndC1 = "Hello\u{202E}dlroW\u{0085}\u{2028}OK"
        #expect(AnnotationKind.sanitizeText(bidiAndC1) == "HellodlroWOK")

        let zalgo = "A" + String(repeating: "\u{0301}", count: 5_000)
        let capped = AnnotationKind.sanitizeText(zalgo)
        #expect(capped.unicodeScalars.count <= AnnotationKind.maxTextScalarCount)
    }

    // MARK: - Presentation Mode & Rounded Corners Tests

    @Test("Rounded presentation style clips outer corners to transparent alpha while preserving interior")
    func roundedPresentationClipsTransparentCorners() throws {
        let base = try makeRetinaTestImage()
        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(x: 100, y: 0, width: 100, height: 100), // 200x200px solid navy
            annotations: [],
            presentationStyle: .rounded
        )

        #expect(output.width == 200)
        #expect(output.height == 200)

        // Exact top-left and bottom-right corner pixels must be fully transparent (alpha == 0).
        #expect(try pixel(in: output, x: 0, y: 0).a == 0)
        #expect(try pixel(in: output, x: 199, y: 199).a == 0)

        // Center pixel must remain opaque navy.
        let center = try pixel(in: output, x: 100, y: 100)
        #expect(center == RGBA(r: 20, g: 40, b: 80, a: 255))
    }

    @Test("Compact presentation style adds 16pt opaque graphite frame with zero white-corner artifacts")
    func compactPresentationAddsOpaqueTightFrameAndPreservesAnnotations() throws {
        let base = try makeRetinaTestImage()
        let redBox = AnnotationItem(
            kind: .rectangle(origin: CGPoint(x: 115, y: 15), end: CGPoint(x: 185, y: 85)),
            color: .red,
            strokeWidth: .medium
        )

        let output = try renderer.render(
            baseImage: base,
            displaySize: displaySize,
            cropRect: CGRect(x: 100, y: 0, width: 100, height: 100), // 200x200px crop
            annotations: [redBox],
            presentationStyle: .compact
        )

        // 16pt padding * 2x scale = 32px per side -> 200 + 64 = 264px.
        #expect(output.width == 264)
        #expect(output.height == 264)

        // Outer corners are fully opaque dark graphite (no transparent alpha -> no white JPEG corners).
        let corner = try pixel(in: output, x: 2, y: 2)
        #expect(corner.a == 255)
        #expect(corner.r < 60 && corner.g < 60 && corner.b < 70)

        // Red rectangle border shifted by 32px padding: crop (100, 30) -> compact (132, 62).
        let borderPixel = try pixel(in: output, x: 132, y: 62)
        #expect(borderPixel.r > 200)
        #expect(borderPixel.g < 90)
    }

    @Test("Framed presentation styles add 2x Retina padding, backdrop, and keep annotations flattened inside")
    func framedPresentationAddsPaddingAndPreservesAnnotations() throws {
        let base = try makeRetinaTestImage()
        let redBox = AnnotationItem(
            kind: .rectangle(origin: CGPoint(x: 115, y: 15), end: CGPoint(x: 185, y: 85)),
            color: .red,
            strokeWidth: .medium
        )

        for style in [PresentationStyle.graphite, .pearl, .ocean] {
            let output = try renderer.render(
                baseImage: base,
                displaySize: displaySize,
                cropRect: CGRect(x: 100, y: 0, width: 100, height: 100), // 200x200px crop
                annotations: [redBox],
                presentationStyle: style
            )

            // 28pt padding * 2x scale = 56px per side -> 200 + 112 = 312px.
            #expect(output.width == 312)
            #expect(output.height == 312)

            // Outer corner is opaque backdrop (alpha == 255).
            #expect(try pixel(in: output, x: 2, y: 2).a == 255)

            // Red rectangle border shifted by 56px padding: logical (150, 15) -> crop (100, 30) -> framed (156, 86).
            let borderPixel = try pixel(in: output, x: 156, y: 86)
            #expect(borderPixel.r > 200)
            #expect(borderPixel.g < 90)
        }
    }
}
