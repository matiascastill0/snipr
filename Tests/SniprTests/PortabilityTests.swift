import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SniprCore

@Suite("Portability")
struct PortabilityTests {

    private let renderer = AnnotationRenderer()
    private let exporter = ImageExporter()

    /// Builds a synthetic display image in an arbitrary color space and pixel dimensions
    /// to simulate different Mac displays (1x external monitor, 2x Retina, 3x HiDPI, Display P3, sRGB).
    private func makeSyntheticDisplay(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.noneSkipFirst.rawValue
        let ctx = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.90, blue: 0.96, alpha: 1.0))
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return try #require(ctx.makeImage())
    }

    @Test("Renders and exports accurately across 1x non-Retina, 2x Retina, and 3x HiDPI displays")
    func displayScaleFactors1x2x3xPortability() throws {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let logicalSize = CGSize(width: 240, height: 160)
        let cropRect = CGRect(x: 20, y: 20, width: 120, height: 80)

        for scale in [CGFloat(1.0), CGFloat(2.0), CGFloat(3.0)] {
            let base = try makeSyntheticDisplay(
                width: Int(logicalSize.width * scale),
                height: Int(logicalSize.height * scale),
                colorSpace: sRGB
            )

            let flattened = try renderer.render(
                baseImage: base,
                displaySize: logicalSize,
                cropRect: cropRect,
                annotations: [
                    AnnotationItem(
                        kind: .rectangle(origin: CGPoint(x: 30, y: 30), end: CGPoint(x: 110, y: 80)),
                        color: .red,
                        strokeWidth: .medium
                    )
                ],
                presentationStyle: .compact
            )

            // 16pt compact padding on each side * scale
            let expectedPadding = Int(round(16.0 * scale)) * 2
            #expect(flattened.width == Int(cropRect.width * scale) + expectedPadding)
            #expect(flattened.height == Int(cropRect.height * scale) + expectedPadding)

            // Encoded PNG carries exact physical DPI (72 * scale) so it pastes 1:1 on any Mac.
            let png = try exporter.encode(flattened, format: .png, quality: 1.0, scaleFactor: scale)
            let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let dpiX = try #require(props[kCGImagePropertyDPIWidth] as? Double)
            #expect(abs(dpiX - Double(72.0 * scale)) < 1.5)
        }
    }

    @Test("Handles Display P3, sRGB, and Generic RGB external monitor color spaces cleanly")
    func displayColorSpacesPortability() throws {
        let candidateSpaces: [CGColorSpace] = [
            CGColorSpace(name: CGColorSpace.displayP3),
            CGColorSpace(name: CGColorSpace.sRGB),
            CGColorSpace(name: CGColorSpace.genericRGBLinear)
        ].compactMap { $0 }

        #expect(candidateSpaces.count == 3)

        let logicalSize = CGSize(width: 160, height: 120)
        for space in candidateSpaces {
            let base = try makeSyntheticDisplay(width: 320, height: 240, colorSpace: space)
            let output = try renderer.render(
                baseImage: base,
                displaySize: logicalSize,
                cropRect: CGRect(x: 10, y: 10, width: 100, height: 80),
                annotations: [
                    AnnotationItem(
                        kind: .text(origin: CGPoint(x: 20, y: 20), content: "Snipr P3", fontSize: 16),
                        color: .white
                    )
                ],
                presentationStyle: .compact
            )
            let jpeg = try exporter.encode(output, format: .jpeg, quality: 0.9, scaleFactor: 2.0)
            let png = try exporter.encode(output, format: .png, quality: 1.0, scaleFactor: 2.0)
            #expect(jpeg.count > 100)
            #expect(png.count > 100)
        }
    }

    @Test("Handles ultra-wide and vertical portrait monitors with all 7 annotation kinds and every style")
    func extremeMonitorGeometriesAndFullPipeline() throws {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let geometries: [(logical: CGSize, crop: CGRect)] = [
            (CGSize(width: 860, height: 240), CGRect(x: 40, y: 20, width: 400, height: 180)), // ultra-wide
            (CGSize(width: 240, height: 640), CGRect(x: 20, y: 60, width: 180, height: 420))  // vertical portrait
        ]

        for geo in geometries {
            let base = try makeSyntheticDisplay(
                width: Int(geo.logical.width),
                height: Int(geo.logical.height),
                colorSpace: sRGB
            )

            let annotations: [AnnotationItem] = [
                AnnotationItem(
                    kind: .blur(origin: CGPoint(x: 50, y: 70), end: CGPoint(x: 110, y: 110), style: .solid),
                    color: .black
                ),
                AnnotationItem(
                    kind: .rectangle(origin: CGPoint(x: 45, y: 65), end: CGPoint(x: 160, y: 150)),
                    color: .red
                ),
                AnnotationItem(
                    kind: .arrow(start: CGPoint(x: 60, y: 80), end: CGPoint(x: 140, y: 120)),
                    color: .blue
                ),
                AnnotationItem(
                    kind: .pen(points: [CGPoint(x: 70, y: 90), CGPoint(x: 95, y: 105), CGPoint(x: 120, y: 95)]),
                    color: .green
                ),
                AnnotationItem(
                    kind: .highlighter(points: [CGPoint(x: 60, y: 130), CGPoint(x: 150, y: 130)]),
                    color: .yellow
                ),
                AnnotationItem(
                    kind: .step(center: CGPoint(x: 80, y: 100), number: 1),
                    color: .orange
                ),
                AnnotationItem(
                    kind: .text(origin: CGPoint(x: 65, y: 115), content: "Verificado", fontSize: 16),
                    color: .white
                )
            ]

            for style in PresentationStyle.allCases {
                let output = try renderer.render(
                    baseImage: base,
                    displaySize: geo.logical,
                    cropRect: geo.crop,
                    annotations: annotations,
                    presentationStyle: style
                )
                #expect(output.width >= Int(geo.crop.width))
                #expect(output.height >= Int(geo.crop.height))
            }
        }
    }

    @Test("Recovers cleanly from stale, unknown, or corrupted UserDefaults migrated from another Mac")
    func corruptedAndMigratedUserDefaultsRecovery() throws {
        let suiteName = "SniprMigration-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Simulate preferences migrated from a future/older version or another user's laptop.
        defaults.set("avif-future-format", forKey: "Snipr.defaultFormat")
        defaults.set(Double.nan, forKey: "Snipr.compressionQuality")
        defaults.set("unknown-blur", forKey: "Snipr.blurStyle")
        defaults.set("unknown-style", forKey: "Snipr.presentationStyle")
        defaults.set("/Users/nonexistent-laptop-user/Desktop/Snipr", forKey: "Snipr.lastSaveDirectoryPath")
        defaults.set(999999, forKey: "Snipr.captureHotkeyKeyCode")
        defaults.set(0, forKey: "Snipr.captureHotkeyModifiers")

        let loaded = CapturePreferences.load(from: defaults)
        #expect(loaded.defaultFormat == .png)
        #expect(loaded.compressionQuality == 0.9)
        #expect(loaded.blurStyle == .solid)
        #expect(loaded.presentationStyle == .compact)
        #expect(loaded.captureHotkey == .defaultCapture)

        // Non-existent path from another Mac must be cleanly rejected so Quick Save falls back to NSSavePanel.
        #expect(exporter.validatedSaveDirectory(from: loaded.lastSaveDirectoryPath) == nil)
    }

    @Test("LaunchAtLoginManager safely reports status outside /Applications without crashing")
    @MainActor
    func launchAtLoginManagerSafeOutsideApplications() {
        let manager = LaunchAtLoginManager()
        // When executed inside swift test (.build/), it is not inside /Applications.
        #expect(!manager.isInstalledInApplicationsFolder())
        // Querying status must never trap on any Mac / CI runner.
        let status = manager.currentStatus()
        #expect(
            status == .enabled
                || status == .notRegistered
                || status == .requiresApproval
                || status == .unavailable
        )
    }

    @Test("All export formats produce valid decodable images for compact framed output")
    func allExportFormatsRoundTripCompactFrame() throws {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let base = try makeSyntheticDisplay(width: 240, height: 180, colorSpace: sRGB)
        let framed = try renderer.render(
            baseImage: base,
            displaySize: CGSize(width: 120, height: 90),
            cropRect: CGRect(x: 10, y: 10, width: 100, height: 70),
            annotations: [],
            presentationStyle: .compact
        )

        for format in ExportFormat.allCases {
            let data = try exporter.encode(framed, format: format, quality: 0.9, scaleFactor: 2.0)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(decoded.width == framed.width)
            #expect(decoded.height == framed.height)
        }
    }
}
