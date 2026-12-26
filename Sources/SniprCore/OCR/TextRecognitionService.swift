import CoreGraphics
import CoreML
import Foundation
import Vision

/// Performs 100% offline, on-device optical character recognition (OCR) using Apple's
/// Vision framework with zero disk I/O and zero network access.
public final class VisionTextRecognitionService: TextRecognizing, Sendable {
    private let forceCPU: Bool

    /// - Parameter forceCPU: Forces CPU compute execution (used automatically in headless CI
    ///   environments without a virtualized GPU/Neural Engine). Defaults to `false` on user Macs.
    public init(forceCPU: Bool = ProcessInfo.processInfo.environment["CI"] != nil) {
        self.forceCPU = forceCPU
    }

    /// Extracts visible text from `image` strictly in-memory using Apple's accurate Vision model.
    /// - Parameter image: Flattened `CGImage` to inspect.
    /// - Returns: Recognized text lines joined with `"\n"` and trimmed of surrounding whitespace.
    public func recognizeText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["es-ES", "en-US"]

        if forceCPU {
            if let stageMap = try? request.supportedComputeStageDevices {
                for (stage, devices) in stageMap {
                    if let cpuDevice = devices.first(where: {
                        if case .cpu = $0 { return true }
                        return false
                    }) {
                        request.setComputeDevice(cpuDevice, for: stage)
                    }
                }
            }
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw OCRError.recognitionFailed(error.localizedDescription)
        }

        let observations = request.results ?? []
        let lines = observations.compactMap { observation in
            observation.topCandidates(1).first?.string
        }
        return lines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
