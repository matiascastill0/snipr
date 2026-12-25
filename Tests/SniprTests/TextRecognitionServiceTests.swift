import CoreGraphics
import Foundation
import Testing
@testable import SniprCore

@Suite("VisionTextRecognitionService")
struct TextRecognitionServiceTests {

    private let renderer = AnnotationRenderer()
    private let ocrService = VisionTextRecognitionService()

    /// Creates a solid dark-slate Retina `CGImage` (`width * 2` x `height * 2` pixels).
    private func makeDarkRetinaBackground(logicalSize: CGSize) throws -> CGImage {
        let width = Int(logicalSize.width * 2.0)
        let height = Int(logicalSize.height * 2.0)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 18      // R
            pixels[i + 1] = 20  // G
            pixels[i + 2] = 26  // B
            pixels[i + 3] = 255 // A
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

    @Test("End-to-end CoreText right-side-up rendering + offline Vision OCR extracts SNIPR 2026")
    func rendersTextRightSideUpAndRecognizesWithOfflineVisionOCR() throws {
        let logicalSize = CGSize(width: 360, height: 140)
        let base = try makeDarkRetinaBackground(logicalSize: logicalSize)

        let textAnnotation = AnnotationItem(
            kind: .text(
                origin: CGPoint(x: 36, y: 40),
                content: "SNIPR 2026",
                fontSize: 42
            ),
            color: .white,
            strokeWidth: .medium
        )

        let flattened = try renderer.render(
            baseImage: base,
            displaySize: logicalSize,
            cropRect: CGRect(origin: .zero, size: logicalSize),
            annotations: [textAnnotation]
        )

        let extracted = try ocrService.recognizeText(in: flattened)
        let normalized = extracted.uppercased()

        #expect(normalized.contains("SNIPR") || normalized.contains("2026"))
    }

    @Test("Blank dark image produces empty OCR text cleanly without throwing")
    func blankImageReturnsEmptyString() throws {
        let base = try makeDarkRetinaBackground(logicalSize: CGSize(width: 120, height: 80))
        let extracted = try ocrService.recognizeText(in: base)
        #expect(extracted.isEmpty)
    }

    @Test("Solid redaction applied before OCR prevents extracting redacted secrets")
    func solidRedactionPreventsOCRExtraction() throws {
        let logicalSize = CGSize(width: 360, height: 140)
        let base = try makeDarkRetinaBackground(logicalSize: logicalSize)

        let secretText = AnnotationItem(
            kind: .text(origin: CGPoint(x: 36, y: 40), content: "SECRET 9999", fontSize: 42),
            color: .white,
            strokeWidth: .medium
        )
        let screenshotWithSecret = try renderer.render(
            baseImage: base,
            displaySize: logicalSize,
            cropRect: CGRect(origin: .zero, size: logicalSize),
            annotations: [secretText]
        )

        let redaction = AnnotationItem(
            kind: .blur(
                origin: CGPoint(x: 20, y: 20),
                end: CGPoint(x: 340, y: 120),
                style: .solid
            )
        )
        let redacted = try renderer.render(
            baseImage: screenshotWithSecret,
            displaySize: logicalSize,
            cropRect: CGRect(origin: .zero, size: logicalSize),
            annotations: [redaction]
        )

        let extracted = try ocrService.recognizeText(in: redacted).uppercased()
        #expect(!extracted.contains("SECRET"))
        #expect(!extracted.contains("9999"))
    }
}
