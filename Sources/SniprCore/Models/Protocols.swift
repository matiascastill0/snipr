import CoreGraphics
import Foundation

/// Captures a frozen full-resolution snapshot of the active display.
public protocol ScreenCapturing: Sendable {
    func captureActiveDisplay(showsCursor: Bool) async throws -> CapturedDisplay
    func hasScreenRecordingPermission() -> Bool
    func requestScreenRecordingPermission()
}

/// Flattens a cropped screenshot together with all vector and blur annotations.
public protocol AnnotationRendering: Sendable {
    /// Renders `annotations` onto `baseImage` cropped to `cropRect` (top-left logical points).
    /// - Parameters:
    ///   - baseImage: Full-display Retina `CGImage`.
    ///   - displaySize: Logical display size in points (`screenFrame.size`).
    ///   - cropRect: Selected region in top-left logical points relative to `displaySize`.
    ///   - annotations: Ordered annotations in top-left logical points relative to `displaySize`.
    /// - Returns: Flattened Retina `CGImage` containing the cropped screenshot plus all annotations.
    func render(
        baseImage: CGImage,
        displaySize: CGSize,
        cropRect: CGRect,
        annotations: [AnnotationItem],
        presentationStyle: PresentationStyle
    ) throws -> CGImage
}

public extension AnnotationRendering {
    func render(
        baseImage: CGImage,
        displaySize: CGSize,
        cropRect: CGRect,
        annotations: [AnnotationItem]
    ) throws -> CGImage {
        try render(
            baseImage: baseImage,
            displaySize: displaySize,
            cropRect: cropRect,
            annotations: annotations,
            presentationStyle: .none
        )
    }
}

/// Errors thrown by the rendering pipeline.
public enum RenderError: LocalizedError, Sendable {
    case invalidCropRect
    case cropFailed
    case contextCreationFailed
    case redactionFailed
    case imageExtractionFailed

    public var errorDescription: String? {
        switch self {
        case .invalidCropRect:
            return "El área de recorte seleccionada no es válida."
        case .cropFailed:
            return "No se pudo recortar la imagen capturada."
        case .contextCreationFailed:
            return "No se pudo crear el contexto gráfico para renderizar las anotaciones."
        case .redactionFailed:
            return "No se pudo aplicar la censura de forma segura sobre el área seleccionada."
        case .imageExtractionFailed:
            return "No se pudo generar la imagen final aplanada."
        }
    }
}

/// Errors thrown by the multi-format export pipeline.
public enum ExportError: LocalizedError, Sendable {
    case destinationCreationFailed(ExportFormat)
    case finalizationFailed(ExportFormat)

    public var errorDescription: String? {
        switch self {
        case .destinationCreationFailed(let format):
            return "No se pudo inicializar el codificador para \(format.displayName)."
        case .finalizationFailed(let format):
            return "No se pudo codificar la imagen en formato \(format.displayName)."
        }
    }
}

/// Encodes flattened images to disk formats and copies them to the macOS clipboard.
public protocol ImageExporting: Sendable {
    func encode(_ image: CGImage, format: ExportFormat, quality: Double, scaleFactor: CGFloat) throws -> Data
    @MainActor func copyToClipboard(_ image: CGImage, scaleFactor: CGFloat) -> Bool
    func suggestedFilename(format: ExportFormat, date: Date) -> String
}

public extension ImageExporting {
    func encode(_ image: CGImage, format: ExportFormat, quality: Double = 0.9) throws -> Data {
        try encode(image, format: format, quality: quality, scaleFactor: 1.0)
    }

    @MainActor func copyToClipboard(_ image: CGImage) -> Bool {
        copyToClipboard(image, scaleFactor: 1.0)
    }
}

/// Errors thrown by the on-device OCR pipeline.
public enum OCRError: LocalizedError, Sendable {
    case recognitionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .recognitionFailed(let detail):
            return "No se pudo extraer texto de la imagen: \(detail)"
        }
    }
}

/// Performs 100% offline on-device text recognition (OCR) on a `CGImage`.
public protocol TextRecognizing: Sendable {
    func recognizeText(in image: CGImage) throws -> String
}
