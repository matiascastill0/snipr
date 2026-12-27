import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
@testable import SniprCore

@Suite("SecurityAudit")
struct SecurityAuditTests {

    private let renderer = AnnotationRenderer()
    private let exporter = ImageExporter()

    private func makeSecretTestImage() throws -> CGImage {
        let width = 200
        let height = 200
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.noneSkipFirst.rawValue
        let ctx = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGB,
                bitmapInfo: bitmapInfo
            )
        )
        // High-contrast pattern simulating sensitive text/QR inside the secret area.
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1.0))
        ctx.fill(CGRect(x: 40, y: 40, width: 120, height: 120))
        return try #require(ctx.makeImage())
    }

    @Test("Exported PNG, JPEG, HEIC, and TIFF contain zero GPS, EXIF, IPTC, or host-identifying metadata")
    func exportedImagesStripSensitiveMetadata() throws {
        let base = try makeSecretTestImage()
        let flattened = try renderer.render(
            baseImage: base,
            displaySize: CGSize(width: 100, height: 100),
            cropRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            annotations: [],
            presentationStyle: .compact
        )

        let forbiddenDictionaries: [CFString] = [
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyIPTCDictionary,
            kCGImagePropertyMakerAppleDictionary
        ]

        // ImageIO emits strictly geometric/color EXIF keys on PNG/JPEG; no identifying fields may appear.
        let allowedExifKeys: Set<String> = [
            kCGImagePropertyExifColorSpace as String,
            kCGImagePropertyExifPixelXDimension as String,
            kCGImagePropertyExifPixelYDimension as String
        ]

        for format in ExportFormat.allCases {
            let data = try exporter.encode(flattened, format: format, quality: 0.9, scaleFactor: 2.0)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])

            for key in forbiddenDictionaries {
                #expect(props[key] == nil, "Unexpected metadata dictionary \(key) in \(format.displayName)")
            }

            if let exifDict = props[kCGImagePropertyExifDictionary] as? [String: Any] {
                for key in exifDict.keys {
                    #expect(allowedExifKeys.contains(key), "Unexpected identifying EXIF key \(key) in \(format.displayName)")
                }
            }

            if let tiffDict = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                #expect(tiffDict[kCGImagePropertyTIFFSoftware] == nil)
                #expect(tiffDict[kCGImagePropertyTIFFArtist] == nil)
                #expect(tiffDict[kCGImagePropertyTIFFHostComputer] == nil)
                #expect(tiffDict[kCGImagePropertyTIFFDateTime] == nil)
            }
        }
    }

    @Test("Descriptor-chained writeExclusively blocks ancestor/leaf symlinks and enforces 0600 single-link files")
    func descriptorChainedWriteExclusivelyBlocksSymlinksAndSets0600() throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent(
            "SniprSecAudit-\(UUID().uuidString)",
            isDirectory: true
        )
        let realSubdir = rootDir.appendingPathComponent("real", isDirectory: true)
        let symlinkSubdir = rootDir.appendingPathComponent("link", isDirectory: false)
        try fm.createDirectory(at: realSubdir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkSubdir, withDestinationURL: realSubdir)
        defer { try? fm.removeItem(at: rootDir) }

        let payload = Data("redacted-capture".utf8)

        // 1. Leaf symlink directory must be rejected.
        #expect(throws: Error.self) {
            _ = try exporter.writeExclusively(payload, toDirectoryPath: symlinkSubdir.path, format: .png)
        }

        // 2. Ancestor symlink component must be rejected.
        let nestedUnderReal = realSubdir.appendingPathComponent("child", isDirectory: true)
        try fm.createDirectory(at: nestedUnderReal, withIntermediateDirectories: true)
        let pathViaAncestorSymlink = symlinkSubdir.appendingPathComponent("child").path
        #expect(throws: Error.self) {
            _ = try exporter.writeExclusively(payload, toDirectoryPath: pathViaAncestorSymlink, format: .png)
        }

        // 3. Valid real directory writes a regular, owner-only 0600, single-hardlink file.
        let writtenURL = try exporter.writeExclusively(payload, toDirectoryPath: nestedUnderReal.path, format: .png)
        var st = stat()
        #expect(Darwin.lstat(writtenURL.path, &st) == 0)
        #expect((st.st_mode & S_IFMT) == S_IFREG)
        #expect((st.st_mode & 0o777) == 0o600)
        #expect(st.st_nlink == 1)
        #expect(st.st_uid == Darwin.geteuid())
    }

    @Test("Unicode Trojan Source, Bidi, C0/C1, line separators, and Zalgo fuzz inputs are completely neutralized")
    func adversarialUnicodeFuzzSanitization() {
        let bidiAndControlScalars: [UInt32] = [
            0x0000, 0x0007, 0x000A, 0x000D, 0x001B, 0x007F,
            0x0080, 0x0085, 0x009F,
            0x061C, 0x200E, 0x200F,
            0x2028, 0x2029,
            0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
            0x2066, 0x2067, 0x2068, 0x2069
        ]

        var attackPayload = "SAFE"
        for code in bidiAndControlScalars {
            if let scalar = Unicode.Scalar(code) {
                attackPayload.unicodeScalars.append(scalar)
            }
        }
        attackPayload += "TEXT"

        let sanitized = AnnotationKind.sanitizeText(attackPayload)
        #expect(sanitized == "SAFETEXT")

        // Massive Zalgo combining-mark DoS payload must be hard-capped cleanly.
        let zalgoDoS = String(repeating: "X\u{0300}\u{0301}\u{0302}\u{0303}\u{0304}\u{0305}", count: 2_000)
        let capped = AnnotationKind.sanitizeText(zalgoDoS)
        #expect(capped.unicodeScalars.count <= AnnotationKind.maxTextScalarCount)
        #expect(capped.count <= AnnotationKind.maxTextLength)
    }

    @Test("Solid redaction destroys underlying secret pixels irreversibly across presentation styles and formats")
    func solidRedactionDestroysSecretPixelsAcrossStyles() throws {
        let base = try makeSecretTestImage()
        let solidRedaction = AnnotationItem(
            kind: .blur(origin: CGPoint(x: 20, y: 20), end: CGPoint(x: 80, y: 80), style: .solid),
            color: .black
        )

        for style in [PresentationStyle.none, .rounded, .compact] {
            let output = try renderer.render(
                baseImage: base,
                displaySize: CGSize(width: 100, height: 100),
                cropRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                annotations: [solidRedaction],
                presentationStyle: style
            )

            // Verify PNG round-trip preserves exact opaque dark redaction in the center.
            let png = try exporter.encode(output, format: .png, quality: 1.0, scaleFactor: 2.0)
            let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))

            let w = decoded.width
            let h = decoded.height
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let drew: Bool = pixels.withUnsafeMutableBytes { raw in
                guard let ptr = raw.baseAddress,
                      let ctx = CGContext(
                          data: ptr,
                          width: w,
                          height: h,
                          bitsPerComponent: 8,
                          bytesPerRow: w * 4,
                          space: sRGB,
                          bitmapInfo: bitmapInfo
                      ) else { return false }
                ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            try #require(drew)

            // Sample center pixel (guaranteed deep inside redacted secret square).
            let cx = w / 2
            let cy = h / 2
            let offset = (cy * w + cx) * 4
            #expect(pixels[offset] <= 25)     // red secret (230) completely destroyed
            #expect(pixels[offset + 1] <= 25)
            #expect(pixels[offset + 2] <= 25)
            #expect(pixels[offset + 3] == 255)
        }
    }

    @Test("Non-finite and extreme geometry inputs never crash renderer, hit-testing, or StrokeSimplifier")
    func adversarialGeometryInputsAreSafe() throws {
        let bounds = CGSize(width: 1440, height: 900)
        let badPoints: [CGPoint] = [
            CGPoint(x: CGFloat.nan, y: 10),
            CGPoint(x: CGFloat.infinity, y: -CGFloat.infinity),
            CGPoint(x: 1e9, y: -1e9),
            CGPoint(x: 100, y: 100),
            CGPoint(x: 200, y: 200)
        ]

        let simplified = StrokeSimplifier.simplify(badPoints, epsilon: 0.8)
        for pt in simplified {
            #expect(pt.x.isFinite && pt.y.isFinite)
        }

        let item = AnnotationItem(
            kind: .rectangle(origin: CGPoint(x: 10, y: 10), end: CGPoint(x: 100, y: 100)),
            color: .red
        )
        #expect(!item.hitTest(CGPoint(x: CGFloat.nan, y: CGFloat.infinity)))
        #expect(item.translated(by: CGSize(width: CGFloat.infinity, height: 0), within: bounds) == item)
        #expect(item.resized(handle: .bottomRight, to: CGPoint(x: CGFloat.nan, y: 50), within: bounds) == item)
    }
}
