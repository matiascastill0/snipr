import AppKit
import CoreGraphics
import Darwin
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

        let imageToEncode: CGImage
        if format == .jpeg, imageHasAlpha(image), let opaqueImage = flattenOntoWhite(image) {
            imageToEncode = opaqueImage
        } else {
            imageToEncode = image
        }

        CGImageDestinationAddImage(destination, imageToEncode, propertyMap as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw ExportError.finalizationFailed(format)
        }

        return mutableData as Data
    }

    private func imageHasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }

    /// Composites transparent rounded corners onto crisp white when saving as JPEG
    /// (since JPEG lacks an alpha channel and would otherwise render black corners).
    private func flattenOntoWhite(_ image: CGImage) -> CGImage? {
        let colorSpace: CGColorSpace = {
            if let cs = image.colorSpace, cs.model == .rgb {
                return cs
            }
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage()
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

    /// Copies plain UTF-8 text (such as OCR output) to the system clipboard.
    @MainActor
    public func copyTextToClipboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Validates a saved Quick Save directory path with full ancestor-symlink, absolute-path,
    /// and writability checks.
    ///
    /// Security properties:
    /// - Rejects `nil`, empty, relative, or NUL-containing paths.
    /// - Rejects symlinks on **any** path component (allowing only macOS's built-in root
    ///   `/var`, `/tmp`, `/etc` -> `/private/*` system links).
    /// - Verifies the final target exists, is a real directory, and is writable by the current user.
    public func validatedSaveDirectory(from path: String?) -> URL? {
        guard let rawPath = path,
              !rawPath.isEmpty,
              rawPath.hasPrefix("/"),
              !rawPath.contains("\0")
        else {
            return nil
        }

        // Reject explicit lexical traversal segments before normalization.
        let rawComponents = rawPath.split(separator: "/", omittingEmptySubsequences: true)
        guard !rawComponents.contains("..") else {
            return nil
        }

        var standardizedPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        while standardizedPath.count > 1 && standardizedPath.hasSuffix("/") {
            standardizedPath.removeLast()
        }

        // Walk every component from root and reject any symlink (except macOS system root links).
        let allowedRootLinks: Set<String> = ["/var", "/tmp", "/etc"]
        let fileManager = FileManager.default
        let components = standardizedPath.split(separator: "/", omittingEmptySubsequences: true)
        var walkedPath = ""
        for component in components {
            walkedPath += "/\(component)"
            guard let attrs = try? fileManager.attributesOfItem(atPath: walkedPath),
                  let entryType = attrs[.type] as? FileAttributeType
            else {
                return nil
            }
            if entryType == .typeSymbolicLink {
                guard allowedRootLinks.contains(walkedPath) else {
                    return nil
                }
            } else if entryType != .typeDirectory {
                return nil
            }
        }

        // Final target itself must never be a symlink and must be a writable directory.
        guard let finalAttrs = try? fileManager.attributesOfItem(atPath: standardizedPath),
              let finalType = finalAttrs[.type] as? FileAttributeType,
              finalType == .typeDirectory,
              fileManager.isWritableFile(atPath: standardizedPath)
        else {
            return nil
        }

        let canonicalPath = URL(fileURLWithPath: standardizedPath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        return URL(fileURLWithPath: canonicalPath, isDirectory: true)
    }

    /// Atomically and exclusively creates a new file inside the validated directory using
    /// POSIX `open(O_DIRECTORY | O_NOFOLLOW)` + `openat(O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)`.
    ///
    /// Immune to TOCTOU file-clobbering races, symlink swaps, and partial-write corruption.
    public func writeExclusively(
        _ data: Data,
        toDirectoryPath directoryPath: String?,
        format: ExportFormat,
        date: Date = Date()
    ) throws -> URL {
        guard let directory = validatedSaveDirectory(from: directoryPath) else {
            throw CocoaError(.fileWriteNoPermission)
        }

        let dirFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { Darwin.close(dirFD) }

        let baseName = suggestedFilename(format: format, date: date)
        let ext = format.fileExtension
        let stem = String(baseName.dropLast(ext.count + 1))

        var candidates: [String] = [baseName]
        candidates.reserveCapacity(1000)
        for suffix in 2...999 {
            candidates.append("\(stem)-\(suffix).\(ext)")
        }
        candidates.append("\(stem)-\(UUID().uuidString.lowercased()).\(ext)")

        for filename in candidates {
            let fd = Darwin.openat(
                dirFD,
                filename,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
                mode_t(0o600)
            )
            if fd < 0 {
                if errno == EEXIST {
                    continue
                }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }

            do {
                try data.withUnsafeBytes { rawBuffer in
                    guard let baseAddress = rawBuffer.baseAddress else { return }
                    var remaining = rawBuffer.count
                    var offset = 0
                    while remaining > 0 {
                        let written = Darwin.write(fd, baseAddress.advanced(by: offset), remaining)
                        if written < 0 {
                            if errno == EINTR { continue }
                            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                        remaining -= written
                        offset += written
                    }
                }
                Darwin.close(fd)
                return directory.appendingPathComponent(filename, isDirectory: false)
            } catch {
                Darwin.close(fd)
                _ = Darwin.unlinkat(dirFD, filename, 0)
                throw error
            }
        }

        throw CocoaError(.fileWriteFileExists)
    }

    /// Returns a collision-free file URL inside `directory` so Quick Save never overwrites
    /// an existing file (appends `-2`, `-3`, ..., `-999`, or a UUID suffix if needed).
    public func uniqueFileURL(
        in directory: URL,
        format: ExportFormat,
        date: Date = Date()
    ) -> URL {
        let fileManager = FileManager.default
        let baseName = suggestedFilename(format: format, date: date)
        let initialURL = directory.appendingPathComponent(baseName, isDirectory: false)
        if !entryExists(at: initialURL, fileManager: fileManager) {
            return initialURL
        }

        let ext = format.fileExtension
        let stem = String(baseName.dropLast(ext.count + 1))

        for suffix in 2...999 {
            let candidate = directory.appendingPathComponent(
                "\(stem)-\(suffix).\(ext)",
                isDirectory: false
            )
            if !entryExists(at: candidate, fileManager: fileManager) {
                return candidate
            }
        }

        let fallbackName = "\(stem)-\(UUID().uuidString.lowercased()).\(ext)"
        return directory.appendingPathComponent(fallbackName, isDirectory: false)
    }

    /// Checks whether a filesystem entry (including a broken symlink) occupies `url`.
    private func entryExists(at url: URL, fileManager: FileManager) -> Bool {
        if fileManager.fileExists(atPath: url.path) {
            return true
        }
        return (try? fileManager.attributesOfItem(atPath: url.path)) != nil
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
