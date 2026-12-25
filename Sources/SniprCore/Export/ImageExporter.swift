import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// Encodes flattened `CGImage` screenshots to native macOS image formats via ImageIO
/// and writes dual PNG + LZW-compressed TIFF representations to `NSPasteboard`.
public final class ImageExporter: ImageExporting, Sendable {

    public init() {}

    /// Encodes `image` into the requested `ExportFormat`, embedding Retina DPI metadata
    /// (`72 * scaleFactor`) so macOS apps display Retina screenshots at true 1:1 physical size.
    /// - Parameters:
    ///   - image: Flattened Retina `CGImage`.
    ///   - format: Target image format (`.png`, `.jpeg`, `.heic`, `.tiff`).
    ///   - quality: Lossy compression quality in `0.0...1.0` (used for JPEG/HEIC).
    ///   - scaleFactor: Display backing scale factor (e.g., `2.0` on Retina displays).
    public func encode(
        _ image: CGImage,
        format: ExportFormat,
        quality: Double = 0.9,
        scaleFactor: CGFloat = 1.0
    ) throws -> Data {
        guard let mutableData = CFDataCreateMutable(kCFAllocatorDefault, 0),
              let destination = CGImageDestinationCreateWithData(
                  mutableData,
                  format.utType.identifier as CFString,
                  1,
                  nil
              )
        else {
            throw ExportError.destinationCreationFailed(format)
        }

        let safeScale: CGFloat = scaleFactor.isFinite ? min(max(scaleFactor, 1.0), 8.0) : 1.0
        let dpi = Double(72.0 * safeScale)
        var propertyMap: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        if format.supportsLossyQuality {
            let safeQuality = quality.isFinite ? min(max(quality, 0.0), 1.0) : 0.9
            propertyMap[kCGImageDestinationLossyCompressionQuality] = safeQuality
        } else if format == .tiff {
            // Lossless LZW compression (5) cuts TIFF clipboard/disk size by 3x–10x vs uncompressed.
            propertyMap[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFCompression: 5
            ]
        }

        CGImageDestinationAddImage(destination, image, propertyMap as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw ExportError.finalizationFailed(format)
        }

        return mutableData as Data
    }

    /// Pre-encodes PNG and LZW-compressed TIFF payloads off the main thread for instant pasteboard writes.
    public func prepareClipboardPayloads(
        _ image: CGImage,
        scaleFactor: CGFloat = 1.0
    ) -> (png: Data?, tiff: Data?) {
        let safeScale: CGFloat = scaleFactor.isFinite ? min(max(scaleFactor, 1.0), 8.0) : 1.0
        let pngData = try? encode(image, format: .png, quality: 1.0, scaleFactor: safeScale)
        let tiffData = try? encode(image, format: .tiff, quality: 1.0, scaleFactor: safeScale)
        return (pngData, tiffData)
    }

    /// Writes pre-encoded clipboard payloads onto `NSPasteboard.general` on `@MainActor`.
    @MainActor
    public func writeClipboardPayloads(png: Data?, tiff: Data?) -> Bool {
        let item = NSPasteboardItem()
        var wroteRepresentation = false

        if let png, item.setData(png, forType: .png) {
            wroteRepresentation = true
        }
        if let tiff, item.setData(tiff, forType: .tiff) {
            wroteRepresentation = true
        }

        guard wroteRepresentation else { return false }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// Copies `image` to the system clipboard with both PNG and LZW-compressed TIFF representations
    /// carrying Retina DPI metadata so browsers, chat apps (Slack, Teams, WhatsApp),
    /// and DPI-aware Apple apps (Notes, Mail, Preview) paste at true 1:1 physical size.
    @MainActor
    public func copyToClipboard(_ image: CGImage, scaleFactor: CGFloat = 1.0) -> Bool {
        let payloads = prepareClipboardPayloads(image, scaleFactor: scaleFactor)
        return writeClipboardPayloads(png: payloads.png, tiff: payloads.tiff)
    }

    /// Generates a timestamped filename like `Snipr-2026-03-15-143022.png` with zero `DateFormatter` overhead.
    public func suggestedFilename(format: ExportFormat, date: Date = Date()) -> String {
        let components = Calendar.autoupdatingCurrent.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        let year = components.year ?? 2026
        let month = components.month ?? 1
        let day = components.day ?? 1
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let second = components.second ?? 0

        let timestamp = String(
            format: "%04d-%02d-%02d-%02d%02d%02d",
            year, month, day, hour, minute, second
        )
        return "Snipr-\(timestamp).\(format.fileExtension)"
    }
}
