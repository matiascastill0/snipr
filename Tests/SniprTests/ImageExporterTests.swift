import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SniprCore

@Suite("ImageExporter")
struct ImageExporterTests {

    private let exporter = ImageExporter()

    /// Creates a deterministic 120x80 RGBA8 test image with a smooth color gradient.
    private func makeTestImage(width: Int = 120, height: Int = 80) throws -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8((x * 255) / max(width - 1, 1))
                pixels[offset + 1] = UInt8((y * 255) / max(height - 1, 1))
                pixels[offset + 2] = UInt8(((x + y) * 127) / max(width + height - 2, 1))
                pixels[offset + 3] = 255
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

    private func decodeImage(from data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    // MARK: - Multi-Format Encoding Tests

    @Test("PNG encoding produces valid signature and round-trips exact dimensions")
    func encodePNG() throws {
        let image = try makeTestImage()
        let data = try exporter.encode(image, format: .png)

        #expect(data.count > 8)
        // PNG magic signature: 89 50 4E 47 0D 0A 1A 0A
        #expect(Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let decoded = try decodeImage(from: data)
        #expect(decoded.width == 120)
        #expect(decoded.height == 80)
    }

    @Test("Retina 2x PNG embeds 144 DPI metadata for 1:1 physical display size")
    func encodePNGRetinaDPI() throws {
        let image = try makeTestImage(width: 240, height: 160)
        let data = try exporter.encode(image, format: .png, quality: 1.0, scaleFactor: 2.0)

        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let dpiWidth = try #require(props[kCGImagePropertyDPIWidth] as? Double)
        let dpiHeight = try #require(props[kCGImagePropertyDPIHeight] as? Double)

        #expect(abs(dpiWidth - 144.0) < 0.5)
        #expect(abs(dpiHeight - 144.0) < 0.5)
    }

    @Test("JPEG encoding produces valid SOI header, respects quality, and round-trips dimensions")
    func encodeJPEGAndCompressionQuality() throws {
        let image = try makeTestImage()
        let highQuality = try exporter.encode(image, format: .jpeg, quality: 0.95)
        let lowQuality = try exporter.encode(image, format: .jpeg, quality: 0.2)

        #expect(highQuality.count > 3)
        // JPEG SOI marker: FF D8 FF
        #expect(Array(highQuality.prefix(3)) == [0xFF, 0xD8, 0xFF])
        #expect(highQuality.count > lowQuality.count)

        let decoded = try decodeImage(from: highQuality)
        #expect(decoded.width == 120)
        #expect(decoded.height == 80)
    }

    @Test("HEIC encoding produces valid ISO ftyp box and round-trips exact dimensions")
    func encodeHEIC() throws {
        let image = try makeTestImage()
        let data = try exporter.encode(image, format: .heic, quality: 0.9)

        #expect(data.count > 12)
        // ISO Base Media File Format header has ASCII "ftyp" at bytes 4..<8.
        #expect(Array(data[4..<8]) == [0x66, 0x74, 0x79, 0x70])

        let decoded = try decodeImage(from: data)
        #expect(decoded.width == 120)
        #expect(decoded.height == 80)
    }

    @Test("TIFF encoding produces valid TIFF header and round-trips exact dimensions")
    func encodeTIFF() throws {
        let image = try makeTestImage()
        let data = try exporter.encode(image, format: .tiff)

        #expect(data.count > 4)
        // TIFF little-endian ("II*\0") or big-endian ("MM\0*") magic header.
        let header = Array(data.prefix(4))
        let isLittleEndianTIFF = header == [0x49, 0x49, 0x2A, 0x00]
        let isBigEndianTIFF = header == [0x4D, 0x4D, 0x00, 0x2A]
        #expect(isLittleEndianTIFF || isBigEndianTIFF)

        let decoded = try decodeImage(from: data)
        #expect(decoded.width == 120)
        #expect(decoded.height == 80)
    }

    // MARK: - Filename Formatting Tests

    @Test("suggestedFilename formats Snipr-yyyy-MM-dd-HHmmss.<ext> for every format")
    func suggestedFilenameFormatting() throws {
        var components = DateComponents()
        components.year = 2026
        components.month = 3
        components.day = 15
        components.hour = 9
        components.minute = 5
        components.second = 7
        components.timeZone = .current

        let fixedDate = try #require(Calendar(identifier: .gregorian).date(from: components))

        #expect(exporter.suggestedFilename(format: .png, date: fixedDate) == "Snipr-2026-03-15-090507.png")
        #expect(exporter.suggestedFilename(format: .jpeg, date: fixedDate) == "Snipr-2026-03-15-090507.jpg")
        #expect(exporter.suggestedFilename(format: .heic, date: fixedDate) == "Snipr-2026-03-15-090507.heic")
        #expect(exporter.suggestedFilename(format: .tiff, date: fixedDate) == "Snipr-2026-03-15-090507.tiff")
    }

    @Test("Encoder sanitizes NaN and out-of-range scaleFactor and quality safely")
    func sanitizesNonFiniteScaleAndQuality() throws {
        let image = try makeTestImage()
        let pngData = try exporter.encode(image, format: .png, quality: .nan, scaleFactor: .nan)
        let jpegData = try exporter.encode(image, format: .jpeg, quality: .infinity, scaleFactor: -3.0)
        let tiffData = try exporter.encode(image, format: .tiff, quality: 1.0, scaleFactor: 2.0)

        #expect(try decodeImage(from: pngData).width == 120)
        #expect(try decodeImage(from: jpegData).width == 120)

        let tiffSource = try #require(CGImageSourceCreateWithData(tiffData as CFData, nil))
        let tiffProps = try #require(CGImageSourceCopyPropertiesAtIndex(tiffSource, 0, nil) as? [CFString: Any])
        let dpiWidth = try #require(tiffProps[kCGImagePropertyDPIWidth] as? Double)
        #expect(abs(dpiWidth - 144.0) < 0.5)
    }

    @Test("CapturePreferences clamps NaN/out-of-range quality and round-trips through UserDefaults")
    func preferencesPersistenceAndSanitization() throws {
        let suiteName = "SniprTests.Preferences.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let invalid = CapturePreferences(compressionQuality: .nan)
        #expect(invalid.compressionQuality == 0.9)

        let custom = CapturePreferences(
            defaultFormat: .heic,
            compressionQuality: 1.5,
            blurStyle: .solid,
            showCursorInCapture: true
        )
        #expect(custom.compressionQuality == 1.0)
        custom.save(to: defaults)

        let loaded = CapturePreferences.load(from: defaults)
        #expect(loaded == custom)
    }
}
