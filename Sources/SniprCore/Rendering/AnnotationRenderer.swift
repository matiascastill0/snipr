import Accelerate
import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import os

/// High-performance, Retina-sharp CoreGraphics + CoreImage renderer that crops a
/// captured display image and flattens vector and censorship annotations onto it.
///
/// Performance & security properties:
/// - Lazily initializes its GPU `CIContext` only when a blur/pixelate annotation is rendered,
///   avoiding Metal runtime overhead at startup.
/// - Uses native opaque BGRX (`byteOrder32Little | noneSkipFirst`) matching `ScreenCaptureKit`
///   for zero R↔B channel swizzling and smaller opaque PNG exports.
/// - Fail-closed redaction: throws `RenderError.redactionFailed` rather than silently
///   exporting unredacted pixels if censorship cannot be applied.
public final class AnnotationRenderer: AnnotationRendering, @unchecked Sendable {

    /// Maximum pixel buffer bytes allowed in the CPU blur fallback (128 MB) to prevent OOM.
    private static let maxCPUBufferBytes = 128 * 1024 * 1024

    /// Sendable wrapper for Apple's thread-safe `CIContext`.
    private struct SendableCIContext: @unchecked Sendable {
        let context: CIContext
    }

    /// Lazily-created GPU `CIContext` guarded by an unfair lock for thread-safe reuse.
    private let ciContextLock = OSAllocatedUnfairLock<SendableCIContext?>(initialState: nil)

    public init() {}

    /// Releases the cached GPU `CIContext` when Snipr returns to idle so Metal shaders
    /// and intermediate buffers (~10–15 MB) are immediately returned to macOS.
    public func releaseCachedResources() {
        ciContextLock.withLock { cached in
            cached = nil
        }
    }

    private func sharedCIContext() -> CIContext {
        let wrapped: SendableCIContext = ciContextLock.withLock { cached in
            if let cached { return cached }
            let isHeadlessCI = ProcessInfo.processInfo.environment["CI"] != nil
            let created = SendableCIContext(
                context: CIContext(options: [
                    .useSoftwareRenderer: isHeadlessCI,
                    .cacheIntermediates: false
                ])
            )
            cached = created
            return created
        }
        return wrapped.context
    }

    public func render(
        baseImage: CGImage,
        displaySize: CGSize,
        cropRect: CGRect,
        annotations: [AnnotationItem],
        presentationStyle: PresentationStyle = .none
    ) throws -> CGImage {
        guard displaySize.width.isFinite,
              displaySize.height.isFinite,
              displaySize.width > 0,
              displaySize.height > 0,
              cropRect.origin.x.isFinite,
              cropRect.origin.y.isFinite,
              cropRect.size.width.isFinite,
              cropRect.size.height.isFinite,
              baseImage.width > 0,
              baseImage.height > 0
        else {
            throw RenderError.invalidCropRect
        }

        let rawScaleX = CGFloat(baseImage.width) / displaySize.width
        let rawScaleY = CGFloat(baseImage.height) / displaySize.height
        guard rawScaleX.isFinite, rawScaleY.isFinite, rawScaleX > 0, rawScaleY > 0 else {
            throw RenderError.invalidCropRect
        }

        let scaleX = rawScaleX
        let scaleY = rawScaleY
        let uniformScale = min(max((scaleX + scaleY) * 0.5, 0.25), 16.0)

        // Clamp cropRect safely inside the logical display bounds (top-left origin).
        let displayBounds = CGRect(origin: .zero, size: displaySize)
        let clampedCrop = cropRect.standardized.intersection(displayBounds)

        guard !clampedCrop.isNull,
              clampedCrop.width * scaleX >= 1.0,
              clampedCrop.height * scaleY >= 1.0
        else {
            throw RenderError.invalidCropRect
        }

        // Convert top-left logical crop rectangle to integral top-left pixel coordinates
        // for `CGImage.cropping(to:)`.
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let pixelMinX = floor(clampedCrop.minX * scaleX)
        let pixelMinY = floor(clampedCrop.minY * scaleY)
        let pixelMaxX = ceil(clampedCrop.maxX * scaleX)
        let pixelMaxY = ceil(clampedCrop.maxY * scaleY)

        let pixelCropRect = CGRect(
            x: pixelMinX,
            y: pixelMinY,
            width: pixelMaxX - pixelMinX,
            height: pixelMaxY - pixelMinY
        ).intersection(imageBounds).integral

        guard !pixelCropRect.isNull,
              pixelCropRect.width >= 1.0,
              pixelCropRect.height >= 1.0
        else {
            throw RenderError.invalidCropRect
        }

        // Fast path: full-display capture with zero annotations and no presentation framing
        // needs no bitmap duplication.
        if annotations.isEmpty && pixelCropRect == imageBounds && presentationStyle == .none {
            return baseImage
        }

        guard let croppedBase = baseImage.cropping(to: pixelCropRect) else {
            throw RenderError.cropFailed
        }

        let targetWidth = croppedBase.width
        let targetHeight = croppedBase.height
        let colorSpace = resolvedColorSpace(from: baseImage)
        let isSinglePassRounded = (presentationStyle == .rounded)

        // Single-pass optimization: for `.rounded` (default), draw directly into an
        // alpha-preserving BGRA context clipped to the rounded path — eliminates a full
        // second CGContext allocation and bitmap copy (2x faster, -50% peak RAM).
        let context = try makeContext(
            width: targetWidth,
            height: targetHeight,
            colorSpace: colorSpace,
            preserveAlpha: isSinglePassRounded
        )

        let canvasRect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        let roundedRadiusPx: CGFloat = isSinglePassRounded
            ? min(presentationStyle.cornerRadius * uniformScale, min(CGFloat(targetWidth), CGFloat(targetHeight)) * 0.5)
            : 0.0

        if isSinglePassRounded {
            context.saveGState()
            let clipPath = CGPath(
                roundedRect: canvasRect,
                cornerWidth: roundedRadiusPx,
                cornerHeight: roundedRadiusPx,
                transform: nil
            )
            context.addPath(clipPath)
            context.clip()
        }

        // Draw the cropped screenshot right-side-up in the default bottom-left CGContext.
        context.draw(croppedBase, in: canvasRect)

        // Logical origin corresponding to the exact cropped pixel origin, preventing
        // subpixel drift between raster pixels and vector annotations.
        let effectiveCropOrigin = CGPoint(
            x: pixelCropRect.minX / scaleX,
            y: pixelCropRect.minY / scaleY
        )

        var hasDrawnPrecedingContent = false

        // Render annotations in chronological order.
        for item in annotations {
            switch item.kind {
            case let .blur(origin, end, style):
                try drawBlur(
                    in: context,
                    croppedBase: croppedBase,
                    canReuseBaseSnapshot: !hasDrawnPrecedingContent,
                    canvasSize: CGSize(width: targetWidth, height: targetHeight),
                    colorSpace: colorSpace,
                    cropOrigin: effectiveCropOrigin,
                    scaleX: scaleX,
                    scaleY: scaleY,
                    uniformScale: uniformScale,
                    origin: origin,
                    end: end,
                    style: style
                )
                hasDrawnPrecedingContent = true

            case .rectangle, .arrow, .pen, .highlighter, .step, .text:
                context.saveGState()
                // Flip into top-left crop-local logical points:
                // 1. Shift logical display coords by -effectiveCropOrigin
                // 2. Scale by (scaleX, -scaleY)
                // 3. Translate up by targetHeight so y=0 sits at the top edge
                context.translateBy(x: 0, y: CGFloat(targetHeight))
                context.scaleBy(x: scaleX, y: -scaleY)
                context.translateBy(x: -effectiveCropOrigin.x, y: -effectiveCropOrigin.y)

                drawVectorAnnotation(item, in: context)

                context.restoreGState()
                hasDrawnPrecedingContent = true
            }
        }

        if isSinglePassRounded {
            context.restoreGState()
            // Subtle architectural inner hairline along the curved perimeter.
            let strokeWidth = max(1.0, uniformScale * 0.75)
            let insetRect = canvasRect.insetBy(dx: strokeWidth * 0.5, dy: strokeWidth * 0.5)
            let insetRadius = max(0.0, roundedRadiusPx - strokeWidth * 0.5)
            let rimPath = CGPath(
                roundedRect: insetRect,
                cornerWidth: insetRadius,
                cornerHeight: insetRadius,
                transform: nil
            )
            context.addPath(rimPath)
            context.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
            context.setLineWidth(strokeWidth)
            context.strokePath()
        }

        guard let flattened = context.makeImage() else {
            throw RenderError.imageExtractionFailed
        }
        guard presentationStyle != .none && !isSinglePassRounded else {
            return flattened
        }
        return try applyPresentationStyle(
            presentationStyle,
            to: flattened,
            scale: uniformScale,
            colorSpace: colorSpace
        )
    }

    // MARK: - Presentation Framing & Rounded Corners

    private func applyPresentationStyle(
        _ style: PresentationStyle,
        to image: CGImage,
        scale: CGFloat,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        let imgWidth = image.width
        let imgHeight = image.height
        let radiusPx = min(
            style.cornerRadius * scale,
            min(CGFloat(imgWidth), CGFloat(imgHeight)) * 0.5
        )

        if style == .rounded {
            // Preserve crisp transparent corners using premultiplied BGRA.
            let alphaContext = try makeContext(
                width: imgWidth,
                height: imgHeight,
                colorSpace: colorSpace,
                preserveAlpha: true
            )
            let rect = CGRect(x: 0, y: 0, width: imgWidth, height: imgHeight)
            let clipPath = CGPath(
                roundedRect: rect,
                cornerWidth: radiusPx,
                cornerHeight: radiusPx,
                transform: nil
            )

            alphaContext.saveGState()
            alphaContext.addPath(clipPath)
            alphaContext.clip()
            alphaContext.draw(image, in: rect)
            alphaContext.restoreGState()

            // Ultra-subtle inner hairline so curved edges read crisply on light and dark apps.
            let strokeWidth = max(1.0, scale * 0.75)
            let insetRect = rect.insetBy(dx: strokeWidth * 0.5, dy: strokeWidth * 0.5)
            let insetRadius = max(0.0, radiusPx - strokeWidth * 0.5)
            let rimPath = CGPath(
                roundedRect: insetRect,
                cornerWidth: insetRadius,
                cornerHeight: insetRadius,
                transform: nil
            )
            alphaContext.addPath(rimPath)
            alphaContext.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
            alphaContext.setLineWidth(strokeWidth)
            alphaContext.strokePath()

            guard let roundedImage = alphaContext.makeImage() else {
                throw RenderError.imageExtractionFailed
            }
            return roundedImage
        }

        // Framed presentation card: architectural backdrop + soft macOS shadow + rounded screenshot.
        let padPx = max(4, Int(round(style.padding * scale)))
        let (totalPad, padOverflow) = padPx.multipliedReportingOverflow(by: 2)
        guard !padOverflow else { throw RenderError.contextCreationFailed }
        let (outWidth, wOverflow) = imgWidth.addingReportingOverflow(totalPad)
        let (outHeight, hOverflow) = imgHeight.addingReportingOverflow(totalPad)
        guard !wOverflow, !hOverflow else { throw RenderError.contextCreationFailed }

        let cardContext = try makeContext(
            width: outWidth,
            height: outHeight,
            colorSpace: colorSpace,
            preserveAlpha: false
        )
        let fullRect = CGRect(x: 0, y: 0, width: outWidth, height: outHeight)

        // 1. Refined architectural linear gradient backdrop.
        let (topColor, bottomColor, shadowAlpha, shadowOffsetY, shadowBlur, rimColor):
            (CGColor, CGColor, CGFloat, CGFloat, CGFloat, CGColor) = {
            switch style {
            case .compact:
                // Tight 16pt dark-graphite bezel: blends cleanly into dark messaging apps
                // (WhatsApp/Slack/Discord) and reads as a crisp Apple frame on light docs.
                return (
                    CGColor(srgbRed: 0.125, green: 0.133, blue: 0.153, alpha: 1.0), // #202227
                    CGColor(srgbRed: 0.078, green: 0.082, blue: 0.094, alpha: 1.0), // #141518
                    0.36,
                    -4.0,
                    10.0,
                    CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)
                )
            case .graphite:
                return (
                    CGColor(srgbRed: 0.149, green: 0.153, blue: 0.173, alpha: 1.0), // #26272C
                    CGColor(srgbRed: 0.075, green: 0.078, blue: 0.090, alpha: 1.0), // #131417
                    0.42,
                    -8.0,
                    18.0,
                    CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16)
                )
            case .pearl:
                return (
                    CGColor(srgbRed: 0.961, green: 0.965, blue: 0.980, alpha: 1.0), // #F5F6FA
                    CGColor(srgbRed: 0.894, green: 0.902, blue: 0.933, alpha: 1.0), // #E4E6EE
                    0.20,
                    -8.0,
                    18.0,
                    CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.08)
                )
            case .ocean:
                return (
                    CGColor(srgbRed: 0.125, green: 0.212, blue: 0.341, alpha: 1.0), // #203657
                    CGColor(srgbRed: 0.078, green: 0.118, blue: 0.196, alpha: 1.0), // #141E32
                    0.40,
                    -8.0,
                    18.0,
                    CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.18)
                )
            case .none, .rounded:
                return (
                    CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0),
                    CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1.0),
                    0.35,
                    -8.0,
                    18.0,
                    CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.15)
                )
            }
        }()

        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [topColor, bottomColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            cardContext.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: fullRect.maxY),
                end: CGPoint(x: fullRect.maxX, y: 0),
                options: []
            )
        } else {
            cardContext.setFillColor(bottomColor)
            cardContext.fill(fullRect)
        }

        let imageRect = CGRect(x: padPx, y: padPx, width: imgWidth, height: imgHeight)
        let roundedPath = CGPath(
            roundedRect: imageRect,
            cornerWidth: radiusPx,
            cornerHeight: radiusPx,
            transform: nil
        )

        // 2. Soft macOS elevation drop shadow behind the rounded screenshot.
        cardContext.saveGState()
        cardContext.setShadow(
            offset: CGSize(width: 0, height: shadowOffsetY * scale),
            blur: shadowBlur * scale,
            color: CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: shadowAlpha)
        )
        cardContext.setFillColor(CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))
        cardContext.addPath(roundedPath)
        cardContext.fillPath()
        cardContext.restoreGState()

        // 3. Draw clipped rounded screenshot.
        cardContext.saveGState()
        cardContext.addPath(roundedPath)
        cardContext.clip()
        cardContext.draw(image, in: imageRect)
        cardContext.restoreGState()

        // 4. Crisp 1px architectural hairline rim.
        let rimWidth = max(1.0, scale * 0.75)
        let rimRect = imageRect.insetBy(dx: rimWidth * 0.5, dy: rimWidth * 0.5)
        let rimRadius = max(0.0, radiusPx - rimWidth * 0.5)
        cardContext.addPath(
            CGPath(
                roundedRect: rimRect,
                cornerWidth: rimRadius,
                cornerHeight: rimRadius,
                transform: nil
            )
        )
        cardContext.setStrokeColor(rimColor)
        cardContext.setLineWidth(rimWidth)
        cardContext.strokePath()

        guard let framed = cardContext.makeImage() else {
            throw RenderError.imageExtractionFailed
        }
        return framed
    }

    // MARK: - Context Creation

    private func resolvedColorSpace(from image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    private func makeContext(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        preserveAlpha: Bool = false
    ) throws -> CGContext {
        // Native BGRX (opaque) for sharp crops or premultiplied BGRA when transparent
        // rounded corners are requested — zero R<->B swizzle from ScreenCaptureKit.
        let alphaInfo: CGImageAlphaInfo = preserveAlpha ? .premultipliedFirst : .noneSkipFirst
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | alphaInfo.rawValue

        let created = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        )

        guard let context = created else {
            throw RenderError.contextCreationFailed
        }

        context.interpolationQuality = .high
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        return context
    }

    // MARK: - Redaction / Blur Rendering

    private func drawBlur(
        in context: CGContext,
        croppedBase: CGImage,
        canReuseBaseSnapshot: Bool,
        canvasSize: CGSize,
        colorSpace: CGColorSpace,
        cropOrigin: CGPoint,
        scaleX: CGFloat,
        scaleY: CGFloat,
        uniformScale: CGFloat,
        origin: CGPoint,
        end: CGPoint,
        style: BlurStyle
    ) throws {
        guard origin.x.isFinite, origin.y.isFinite, end.x.isFinite, end.y.isFinite else {
            return
        }

        let logicalRect = AnnotationKind.normalizedRect(from: origin, to: end)
        guard logicalRect.width > 0, logicalRect.height > 0 else { return }

        // Convert top-left display logical coordinates to top-left crop-local pixel coordinates.
        let topLeftPixelRect = CGRect(
            x: (logicalRect.minX - cropOrigin.x) * scaleX,
            y: (logicalRect.minY - cropOrigin.y) * scaleY,
            width: logicalRect.width * scaleX,
            height: logicalRect.height * scaleY
        )

        let canvasBounds = CGRect(origin: .zero, size: canvasSize)
        let clampedTopLeft = topLeftPixelRect.intersection(canvasBounds)
        guard !clampedTopLeft.isNull,
              clampedTopLeft.width >= 1.0,
              clampedTopLeft.height >= 1.0
        else {
            return
        }

        // Integral top-left and bottom-left pixel rects so boundary pixels are 100% replaced
        // with zero antialiased edge leakage from underlying unredacted content.
        let topLeftIntegralRect = clampedTopLeft.integral.intersection(canvasBounds)
        guard !topLeftIntegralRect.isNull,
              topLeftIntegralRect.width >= 1.0,
              topLeftIntegralRect.height >= 1.0
        else {
            return
        }

        let renderRect = CGRect(
            x: topLeftIntegralRect.minX,
            y: canvasSize.height - topLeftIntegralRect.maxY,
            width: topLeftIntegralRect.width,
            height: topLeftIntegralRect.height
        )

        // Solid blackout: information-theoretically irreversible, O(1) fast fill.
        if style == .solid {
            context.saveGState()
            context.setShouldAntialias(false)
            context.setFillColor(CGColor(srgbRed: 0.063, green: 0.063, blue: 0.071, alpha: 1.0))
            context.fill(renderRect)
            context.restoreGState()
            return
        }

        // Reuse `croppedBase` when no prior annotations exist to avoid a full-canvas CoW copy.
        let snapshot: CGImage
        if canReuseBaseSnapshot {
            snapshot = croppedBase
        } else if let current = context.makeImage() {
            snapshot = current
        } else {
            throw RenderError.redactionFailed
        }

        guard let patch = makeCoreImageBlurredPatch(
            snapshot: snapshot,
            topLeftIntegralRect: topLeftIntegralRect,
            colorSpace: colorSpace,
            style: style,
            uniformScale: uniformScale
        ) ?? makeCPUBlurredPatch(
            snapshot: snapshot,
            topLeftIntegralRect: topLeftIntegralRect,
            colorSpace: colorSpace,
            style: style,
            uniformScale: uniformScale
        ) else {
            // Fail closed: never export unredacted pixels silently.
            throw RenderError.redactionFailed
        }

        context.saveGState()
        context.setShouldAntialias(false)
        context.clip(to: renderRect)
        context.draw(patch, in: renderRect)
        context.restoreGState()
    }

    /// Primary GPU-accelerated CoreImage obfuscation pass (`CIPixellate` / `CIGaussianBlur`)
    /// cropped to a tight Region of Interest (ROI) so blurring a small region inside a 5K
    /// capture runs in `O(W_blur * H_blur)` instead of `O(W_screen * H_screen)`.
    private func makeCoreImageBlurredPatch(
        snapshot: CGImage,
        topLeftIntegralRect: CGRect,
        colorSpace: CGColorSpace,
        style: BlurStyle,
        uniformScale: CGFloat
    ) -> CGImage? {
        let imageBounds = CGRect(x: 0, y: 0, width: snapshot.width, height: snapshot.height)
        let filterParam: CGFloat
        let roiMargin: CGFloat
        switch style {
        case .solid:
            return nil
        case .pixelate:
            filterParam = min(max(16.0 * uniformScale, 4.0), 256.0)
            roiMargin = ceil(filterParam * 2.0)
        case .gaussian:
            filterParam = min(max(14.0 * uniformScale, 2.0), 160.0)
            roiMargin = ceil(filterParam * 3.0)
        }

        // Crop only the padded ROI around the blur rectangle (zero-copy subimage in CoreGraphics).
        let roiTopLeft = topLeftIntegralRect
            .insetBy(dx: -roiMargin, dy: -roiMargin)
            .intersection(imageBounds)
            .integral
        guard !roiTopLeft.isNull,
              roiTopLeft.width >= 1.0,
              roiTopLeft.height >= 1.0,
              let roiSnapshot = snapshot.cropping(to: roiTopLeft)
        else {
            return nil
        }

        // Convert target rect into ROI-local bottom-left coordinates for CIImage.
        let localTopLeft = CGRect(
            x: topLeftIntegralRect.minX - roiTopLeft.minX,
            y: topLeftIntegralRect.minY - roiTopLeft.minY,
            width: topLeftIntegralRect.width,
            height: topLeftIntegralRect.height
        )
        let localRenderRect = CGRect(
            x: localTopLeft.minX,
            y: roiTopLeft.height - localTopLeft.maxY,
            width: localTopLeft.width,
            height: localTopLeft.height
        )

        let ciInput = CIImage(cgImage: roiSnapshot)
        let clampedInput = ciInput.clampedToExtent()

        let filteredOutput: CIImage?
        switch style {
        case .solid:
            return nil

        case .pixelate:
            let filter = CIFilter.pixellate()
            filter.inputImage = clampedInput
            filter.center = CGPoint(x: localRenderRect.midX, y: localRenderRect.midY)
            filter.scale = Float(filterParam)
            filteredOutput = filter.outputImage?.cropped(to: ciInput.extent)

        case .gaussian:
            let filter = CIFilter.gaussianBlur()
            filter.inputImage = clampedInput
            filter.radius = Float(filterParam)
            filteredOutput = filter.outputImage?.cropped(to: ciInput.extent)
        }

        guard let outputImage = filteredOutput else { return nil }

        return sharedCIContext().createCGImage(
            outputImage,
            from: localRenderRect,
            format: .RGBA8,
            colorSpace: colorSpace
        )
    }

    /// Pure-CPU RGBA8 fallback used only if GPU/CoreImage is unavailable (e.g. headless CI
    /// or restricted sandboxes), guaranteeing sensitive regions are never skipped.
    private func makeCPUBlurredPatch(
        snapshot: CGImage,
        topLeftIntegralRect: CGRect,
        colorSpace: CGColorSpace,
        style: BlurStyle,
        uniformScale: CGFloat
    ) -> CGImage? {
        guard let patch = snapshot.cropping(to: topLeftIntegralRect) else { return nil }
        let width = patch.width
        let height = patch.height
        guard width > 0, height > 0 else { return nil }

        let (bytesPerRow, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow else { return nil }
        let (totalBytes, totalOverflow) = height.multipliedReportingOverflow(by: bytesPerRow)
        let allowedBytes = (style == .gaussian) ? (Self.maxCPUBufferBytes / 3) : Self.maxCPUBufferBytes
        guard !totalOverflow, totalBytes <= allowedBytes else { return nil }

        var buffer = [UInt8](repeating: 0, count: totalBytes)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        let fallbackSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        var usedColorSpace = colorSpace
        let drewPatch: Bool = buffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return false }
            let readContext: CGContext?
            if let primary = CGContext(
                data: baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                readContext = primary
            } else {
                usedColorSpace = fallbackSpace
                readContext = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: fallbackSpace,
                    bitmapInfo: bitmapInfo
                )
            }
            guard let readContext else { return false }
            readContext.draw(patch, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drewPatch else { return nil }

        switch style {
        case .solid:
            return nil

        case .pixelate:
            let blockSize = min(max(Int(round(16.0 * uniformScale)), 4), 256)
            var by = 0
            while by < height {
                let yEnd = min(by + blockSize, height)
                var bx = 0
                while bx < width {
                    let xEnd = min(bx + blockSize, width)
                    var sumR = 0, sumG = 0, sumB = 0, sumA = 0
                    let count = (yEnd - by) * (xEnd - bx)
                    for y in by..<yEnd {
                        let row = y * bytesPerRow
                        for x in bx..<xEnd {
                            let idx = row + x * 4
                            sumR += Int(buffer[idx])
                            sumG += Int(buffer[idx + 1])
                            sumB += Int(buffer[idx + 2])
                            sumA += Int(buffer[idx + 3])
                        }
                    }
                    let avgR = UInt8(sumR / count)
                    let avgG = UInt8(sumG / count)
                    let avgB = UInt8(sumB / count)
                    let avgA = UInt8(sumA / count)
                    for y in by..<yEnd {
                        let row = y * bytesPerRow
                        for x in bx..<xEnd {
                            let idx = row + x * 4
                            buffer[idx] = avgR
                            buffer[idx + 1] = avgG
                            buffer[idx + 2] = avgB
                            buffer[idx + 3] = avgA
                        }
                    }
                    bx += blockSize
                }
                by += blockSize
            }

        case .gaussian:
            // Three-pass SIMD-accelerated vImage box convolve (ARM NEON) approximates Gaussian
            // blur 20-40x faster than scalar Swift loops with zero external dependencies.
            let radius = min(max(Int(round(14.0 * uniformScale * 0.6)), 2), 128)
            var kernel = UInt32(radius * 2 + 1)
            if kernel.isMultiple(of: 2) { kernel += 1 }

            var scratch = [UInt8](repeating: 0, count: totalBytes)
            let vImageSucceeded: Bool = buffer.withUnsafeMutableBytes { bufRaw in
                scratch.withUnsafeMutableBytes { scrRaw in
                    guard let bufPtr = bufRaw.baseAddress, let scrPtr = scrRaw.baseAddress else {
                        return false
                    }
                    var srcBuf = vImage_Buffer(
                        data: bufPtr,
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: bytesPerRow
                    )
                    var dstBuf = vImage_Buffer(
                        data: scrPtr,
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: bytesPerRow
                    )
                    let flags = vImage_Flags(kvImageEdgeExtend)
                    // 3 passes: buf->scr, scr->buf, buf->scr, then copy back or 4th pass?
                    // 3 passes ending in `buf`: copy once or run 2+1 cleanly:
                    guard vImageBoxConvolve_ARGB8888(&srcBuf, &dstBuf, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError,
                          vImageBoxConvolve_ARGB8888(&dstBuf, &srcBuf, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError,
                          vImageBoxConvolve_ARGB8888(&srcBuf, &dstBuf, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError
                    else {
                        return false
                    }
                    memcpy(bufPtr, scrPtr, totalBytes)
                    return true
                }
            }
            if !vImageSucceeded {
                scratch = buffer
                for _ in 0..<3 {
                    boxBlurHorizontal(src: buffer, dst: &scratch, width: width, height: height, radius: radius)
                    boxBlurVertical(src: scratch, dst: &buffer, width: width, height: height, radius: radius)
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(buffer) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: usedColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private func boxBlurHorizontal(
        src: [UInt8],
        dst: inout [UInt8],
        width: Int,
        height: Int,
        radius: Int
    ) {
        let kernelSize = radius * 2 + 1
        let bytesPerRow = width * 4
        for y in 0..<height {
            let row = y * bytesPerRow
            var sumR = 0, sumG = 0, sumB = 0, sumA = 0
            for dx in -radius...radius {
                let cx = min(max(dx, 0), width - 1)
                let idx = row + cx * 4
                sumR += Int(src[idx])
                sumG += Int(src[idx + 1])
                sumB += Int(src[idx + 2])
                sumA += Int(src[idx + 3])
            }
            for x in 0..<width {
                let dstIdx = row + x * 4
                dst[dstIdx] = UInt8(sumR / kernelSize)
                dst[dstIdx + 1] = UInt8(sumG / kernelSize)
                dst[dstIdx + 2] = UInt8(sumB / kernelSize)
                dst[dstIdx + 3] = UInt8(sumA / kernelSize)

                let removeX = min(max(x - radius, 0), width - 1)
                let addX = min(max(x + radius + 1, 0), width - 1)
                let rIdx = row + removeX * 4
                let aIdx = row + addX * 4
                sumR += Int(src[aIdx]) - Int(src[rIdx])
                sumG += Int(src[aIdx + 1]) - Int(src[rIdx + 1])
                sumB += Int(src[aIdx + 2]) - Int(src[rIdx + 2])
                sumA += Int(src[aIdx + 3]) - Int(src[rIdx + 3])
            }
        }
    }

    private func boxBlurVertical(
        src: [UInt8],
        dst: inout [UInt8],
        width: Int,
        height: Int,
        radius: Int
    ) {
        let kernelSize = radius * 2 + 1
        let bytesPerRow = width * 4
        var sums = [Int](repeating: 0, count: bytesPerRow)

        // Seed row-major sliding window across all columns for cache-friendly access.
        for dy in -radius...radius {
            let cy = min(max(dy, 0), height - 1)
            let row = cy * bytesPerRow
            for i in 0..<bytesPerRow {
                sums[i] += Int(src[row + i])
            }
        }

        for y in 0..<height {
            let dstRow = y * bytesPerRow
            let removeRow = min(max(y - radius, 0), height - 1) * bytesPerRow
            let addRow = min(max(y + radius + 1, 0), height - 1) * bytesPerRow

            for i in 0..<bytesPerRow {
                dst[dstRow + i] = UInt8(sums[i] / kernelSize)
                sums[i] += Int(src[addRow + i]) - Int(src[removeRow + i])
            }
        }
    }

    // MARK: - Vector Annotation Rendering (CoreGraphics)

    private func drawVectorAnnotation(_ item: AnnotationItem, in context: CGContext) {
        switch item.kind {
        case let .rectangle(origin, end):
            drawRectangle(origin: origin, end: end, item: item, in: context)

        case let .arrow(start, end):
            drawArrow(start: start, end: end, item: item, in: context)

        case let .pen(points):
            drawStroke(
                points: points,
                color: item.color.cgColor,
                lineWidth: item.strokeWidth.pointWidth,
                in: context
            )

        case let .highlighter(points):
            let rgba = item.color.rgba
            let translucentColor = CGColor(
                srgbRed: rgba.r,
                green: rgba.g,
                blue: rgba.b,
                alpha: 0.36
            )
            drawStroke(
                points: points,
                color: translucentColor,
                lineWidth: item.strokeWidth.pointWidth * 3.6,
                in: context
            )

        case let .step(center, number):
            drawStep(center: center, number: number, item: item, in: context)

        case let .text(origin, content, fontSize):
            drawText(origin: origin, content: content, fontSize: fontSize, item: item, in: context)

        case .blur:
            break
        }
    }

    private func drawRectangle(
        origin: CGPoint,
        end: CGPoint,
        item: AnnotationItem,
        in context: CGContext
    ) {
        guard origin.x.isFinite, origin.y.isFinite, end.x.isFinite, end.y.isFinite else { return }
        let rect = AnnotationKind.normalizedRect(from: origin, to: end)
        guard rect.width > 0 || rect.height > 0 else { return }

        context.setStrokeColor(item.color.cgColor)
        context.setLineWidth(item.strokeWidth.pointWidth)
        context.setLineJoin(.round)
        context.setLineCap(.round)

        if rect.width > 0 && rect.height > 0 {
            let cornerRadius = min(3.0, min(rect.width, rect.height) * 0.5)
            let path = CGPath(
                roundedRect: rect,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            context.addPath(path)
        } else {
            context.move(to: origin)
            context.addLine(to: end)
        }
        context.strokePath()
    }

    private func drawArrow(
        start: CGPoint,
        end: CGPoint,
        item: AnnotationItem,
        in context: CGContext
    ) {
        guard start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else { return }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length.isFinite, length >= 1.0 else { return }

        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux

        let lineWidth = item.strokeWidth.pointWidth
        let headLength = min(max(lineWidth * 3.8, 12.0), length * 0.55)
        let headHalfWidth = headLength * 0.52

        let baseCenter = CGPoint(
            x: end.x - ux * headLength,
            y: end.y - uy * headLength
        )

        let shaftTrim = max(headLength * 0.72, lineWidth * 0.55)
        if length > shaftTrim {
            let shaftEnd = CGPoint(
                x: end.x - ux * shaftTrim,
                y: end.y - uy * shaftTrim
            )
            context.setStrokeColor(item.color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: start)
            context.addLine(to: shaftEnd)
            context.strokePath()
        }

        let leftCorner = CGPoint(
            x: baseCenter.x + px * headHalfWidth,
            y: baseCenter.y + py * headHalfWidth
        )
        let rightCorner = CGPoint(
            x: baseCenter.x - px * headHalfWidth,
            y: baseCenter.y - py * headHalfWidth
        )

        context.setFillColor(item.color.cgColor)
        context.beginPath()
        context.move(to: end)
        context.addLine(to: leftCorner)
        context.addLine(to: rightCorner)
        context.closePath()
        context.fillPath()
    }

    private func drawStroke(
        points: [CGPoint],
        color: CGColor,
        lineWidth: CGFloat,
        in context: CGContext
    ) {
        let finitePoints = points.filter { $0.x.isFinite && $0.y.isFinite }
        guard let first = finitePoints.first else { return }

        if finitePoints.count == 1 {
            let radius = lineWidth * 0.5
            let dotRect = CGRect(
                x: first.x - radius,
                y: first.y - radius,
                width: lineWidth,
                height: lineWidth
            )
            context.setFillColor(color)
            context.fillEllipse(in: dotRect)
            return
        }

        let path = CGMutablePath()
        path.move(to: first)

        if finitePoints.count == 2 {
            path.addLine(to: finitePoints[1])
        } else {
            let firstMid = midpoint(first, finitePoints[1])
            path.addLine(to: firstMid)

            for index in 1..<(finitePoints.count - 1) {
                let mid = midpoint(finitePoints[index], finitePoints[index + 1])
                path.addQuadCurve(to: mid, control: finitePoints[index])
            }
            path.addLine(to: finitePoints[finitePoints.count - 1])
        }

        context.setStrokeColor(color)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path)
        context.strokePath()
    }

    private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
    }

    // MARK: - Step Badge & Text Rendering (CoreText)

    private func drawStep(
        center: CGPoint,
        number: Int,
        item: AnnotationItem,
        in context: CGContext
    ) {
        guard center.x.isFinite, center.y.isFinite else { return }

        let clampedNumber = min(max(number, 1), 999)
        let radius: CGFloat
        switch item.strokeWidth {
        case .thin: radius = 11.0
        case .medium: radius = 13.5
        case .thick: radius = 16.0
        }

        let isLightFill = (item.color == .white || item.color == .yellow)
        let circleRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )

        // Filled circular badge with a subtle drop shadow for depth over busy backgrounds.
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -1.5),
            blur: 2.5,
            color: CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.25)
        )
        context.setFillColor(item.color.cgColor)
        context.fillEllipse(in: circleRect)
        context.restoreGState()

        // Crisp 1.5pt contrasting outline around the badge perimeter.
        let outlineColor = isLightFill
            ? CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.28)
            : CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.94)
        context.saveGState()
        context.setStrokeColor(outlineColor)
        context.setLineWidth(1.5)
        context.strokeEllipse(in: circleRect.insetBy(dx: 0.75, dy: 0.75))
        context.restoreGState()

        // Contrasting bold SF Pro Rounded numeral centered visually inside the circle.
        let textColor = isLightFill
            ? CGColor(srgbRed: 20.0 / 255.0, green: 20.0 / 255.0, blue: 22.0 / 255.0, alpha: 1.0)
            : CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

        let label = "\(clampedNumber)"
        let baseFontScale: CGFloat
        switch label.count {
        case 1: baseFontScale = 1.15
        case 2: baseFontScale = 0.96
        default: baseFontScale = 0.76
        }

        var fontSize = radius * baseFontScale
        guard var line = makeCTLine(
            text: label,
            font: makeStepFont(size: fontSize),
            color: textColor
        ) else {
            return
        }

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var typographicWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let maxLabelWidth = radius * 1.65
        if typographicWidth > maxLabelWidth, typographicWidth > 0 {
            fontSize *= (maxLabelWidth / typographicWidth)
            if let resizedLine = makeCTLine(
                text: label,
                font: makeStepFont(size: fontSize),
                color: textColor
            ) {
                line = resizedLine
                typographicWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            }
        }

        // Flip locally into unflipped glyph space at `center` so CoreText glyphs render right-side-up.
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: 1.0, y: -1.0)
        context.textMatrix = .identity
        context.textPosition = .zero

        let imageBounds = CTLineGetImageBounds(line, context)
        let visualMidX: CGFloat
        let visualMidY: CGFloat
        if !imageBounds.isNull,
           !imageBounds.isEmpty,
           imageBounds.midX.isFinite,
           imageBounds.midY.isFinite
        {
            visualMidX = imageBounds.midX
            visualMidY = imageBounds.midY
        } else {
            visualMidX = typographicWidth * 0.5
            visualMidY = (ascent - descent) * 0.5
        }

        context.textPosition = CGPoint(x: -visualMidX, y: -visualMidY)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func drawText(
        origin: CGPoint,
        content: String,
        fontSize: CGFloat,
        item: AnnotationItem,
        in context: CGContext
    ) {
        guard origin.x.isFinite, origin.y.isFinite else { return }

        let sanitized = AnnotationKind.sanitizeText(content)
        guard !sanitized.isEmpty else { return }

        let safeFontSize = fontSize.isFinite ? min(max(fontSize, 10.0), 72.0) : 18.0
        let font = makeTextFont(size: safeFontSize)
        guard let line = makeCTLine(text: sanitized, font: font, color: item.color.cgColor) else {
            return
        }

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let typographicWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        guard typographicWidth.isFinite,
              typographicWidth > 0,
              ascent.isFinite,
              descent.isFinite,
              (ascent + descent) > 0
        else {
            return
        }

        let textWidth = ceil(typographicWidth)
        let textHeight = ceil(ascent + descent)
        let horizontalPadding: CGFloat = 6.0
        let verticalPadding: CGFloat = 3.0
        let cornerRadius: CGFloat = 5.0

        let pillRect = CGRect(
            x: origin.x,
            y: origin.y,
            width: textWidth + horizontalPadding * 2.0,
            height: textHeight + verticalPadding * 2.0
        )

        // Sleek high-contrast rounded backdrop pill so text stays crisp over any screenshot.
        let backdropColor: CGColor = (item.color == .black)
            ? CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.88)
            : CGColor(srgbRed: 18.0 / 255.0, green: 18.0 / 255.0, blue: 22.0 / 255.0, alpha: 0.78)

        context.saveGState()
        let clampedRadius = min(cornerRadius, min(pillRect.width, pillRect.height) * 0.5)
        let pillPath = CGPath(
            roundedRect: pillRect,
            cornerWidth: clampedRadius,
            cornerHeight: clampedRadius,
            transform: nil
        )
        context.setFillColor(backdropColor)
        context.addPath(pillPath)
        context.fillPath()
        context.restoreGState()

        // Flip locally at the text baseline so CoreText glyphs render right-side-up.
        let baselineX = origin.x + horizontalPadding
        let baselineY = origin.y + verticalPadding + ascent

        context.saveGState()
        context.translateBy(x: baselineX, y: baselineY)
        context.scaleBy(x: 1.0, y: -1.0)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func makeStepFont(size: CGFloat) -> CTFont {
        let baseFont = NSFont.systemFont(ofSize: size, weight: .bold)
        if let roundedDescriptor = baseFont.fontDescriptor.withDesign(.rounded),
           let roundedFont = NSFont(descriptor: roundedDescriptor, size: size)
        {
            return roundedFont as CTFont
        }
        return baseFont as CTFont
    }

    private func makeTextFont(size: CGFloat) -> CTFont {
        NSFont.systemFont(ofSize: size, weight: .semibold) as CTFont
    }

    private func makeCTLine(text: String, font: CTFont, color: CGColor) -> CTLine? {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        guard let attributed = CFAttributedStringCreate(
            kCFAllocatorDefault,
            text as CFString,
            attributes as CFDictionary
        ) else {
            return nil
        }
        return CTLineCreateWithAttributedString(attributed)
    }
}
