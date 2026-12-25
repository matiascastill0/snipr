import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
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
            let created = SendableCIContext(
                context: CIContext(options: [
                    .useSoftwareRenderer: false,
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
        annotations: [AnnotationItem]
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

        // Fast path: full-display capture with zero annotations needs no bitmap duplication.
        if annotations.isEmpty && pixelCropRect == imageBounds {
            return baseImage
        }

        guard let croppedBase = baseImage.cropping(to: pixelCropRect) else {
            throw RenderError.cropFailed
        }

        let targetWidth = croppedBase.width
        let targetHeight = croppedBase.height
        let colorSpace = resolvedColorSpace(from: baseImage)
        let context = try makeContext(
            width: targetWidth,
            height: targetHeight,
            colorSpace: colorSpace
        )

        // Draw the cropped screenshot right-side-up in the default bottom-left CGContext.
        let canvasRect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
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

            case .rectangle, .arrow, .pen, .highlighter:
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

        guard let flattened = context.makeImage() else {
            throw RenderError.imageExtractionFailed
        }
        return flattened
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
        colorSpace: CGColorSpace
    ) throws -> CGContext {
        // Native opaque BGRX matches ScreenCaptureKit's 32BGRA with zero R<->B swizzle
        // and strips unnecessary alpha channels on PNG/JPEG/HEIC export.
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.noneSkipFirst.rawValue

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
            renderRect: renderRect,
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

    /// Primary GPU-accelerated CoreImage obfuscation pass (`CIPixellate` / `CIGaussianBlur`).
    private func makeCoreImageBlurredPatch(
        snapshot: CGImage,
        renderRect: CGRect,
        colorSpace: CGColorSpace,
        style: BlurStyle,
        uniformScale: CGFloat
    ) -> CGImage? {
        let ciInput = CIImage(cgImage: snapshot)
        // Clamp edges infinitely so blur/pixelate never pulls transparent/black pixels across borders.
        let clampedInput = ciInput.clampedToExtent()

        let filteredOutput: CIImage?
        switch style {
        case .solid:
            return nil

        case .pixelate:
            let filter = CIFilter.pixellate()
            filter.inputImage = clampedInput
            filter.center = CGPoint(x: renderRect.midX, y: renderRect.midY)
            filter.scale = Float(min(max(16.0 * uniformScale, 4.0), 256.0))
            filteredOutput = filter.outputImage?.cropped(to: ciInput.extent)

        case .gaussian:
            let filter = CIFilter.gaussianBlur()
            filter.inputImage = clampedInput
            filter.radius = Float(min(max(14.0 * uniformScale, 2.0), 160.0))
            filteredOutput = filter.outputImage?.cropped(to: ciInput.extent)
        }

        guard let outputImage = filteredOutput else { return nil }

        return sharedCIContext().createCGImage(
            outputImage,
            from: renderRect,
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
        guard !totalOverflow, totalBytes <= Self.maxCPUBufferBytes else { return nil }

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
            // Three-pass edge-clamped separable box blur closely approximates Gaussian blur in O(W*H).
            let radius = min(max(Int(round(14.0 * uniformScale * 0.6)), 2), 128)
            var scratch = buffer
            for _ in 0..<3 {
                boxBlurHorizontal(src: buffer, dst: &scratch, width: width, height: height, radius: radius)
                boxBlurVertical(src: scratch, dst: &buffer, width: width, height: height, radius: radius)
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
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 1.0 else { return }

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
        guard let first = points.first else { return }

        if points.count == 1 {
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

        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            let firstMid = midpoint(first, points[1])
            path.addLine(to: firstMid)

            for index in 1..<(points.count - 1) {
                let mid = midpoint(points[index], points[index + 1])
                path.addQuadCurve(to: mid, control: points[index])
            }
            path.addLine(to: points[points.count - 1])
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
}
