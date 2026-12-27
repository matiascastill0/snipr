import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Supported export formats using native macOS `CGImageDestination`.
public enum ExportFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case png
    case jpeg
    case heic
    case tiff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    public var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    public var supportsLossyQuality: Bool {
        switch self {
        case .jpeg, .heic: return true
        case .png, .tiff: return false
        }
    }
}

/// Interactive tools available on the capture overlay.
public enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case select
    case rectangle
    case arrow
    case pen
    case highlighter
    case step
    case text
    case blur

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .select: return "Mover / Editar"
        case .rectangle: return "Cuadro"
        case .arrow: return "Flecha"
        case .pen: return "Lápiz"
        case .highlighter: return "Resaltador"
        case .step: return "Pasos"
        case .text: return "Texto"
        case .blur: return "Ocultar"
        }
    }

    public var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .step: return "1.circle"
        case .text: return "textformat"
        case .blur: return "checkerboard.rectangle"
        }
    }

    public var shortcutHint: String {
        switch self {
        case .select: return "V"
        case .rectangle: return "R"
        case .arrow: return "A"
        case .pen: return "P"
        case .highlighter: return "H"
        case .step: return "N"
        case .text: return "T"
        case .blur: return "B"
        }
    }
}

/// Censorship filter style for the `.blur` tool.
///
/// - `solid`: Truly irreversible opaque blackout — recommended for passwords, API keys, and PII.
/// - `pixelate`: Visual mosaic obfuscation baked into the flattened output.
/// - `gaussian`: Visual Gaussian blur baked into the flattened output.
public enum BlurStyle: String, CaseIterable, Identifiable, Sendable, Codable {
    case solid
    case pixelate
    case gaussian

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .solid: return "Sólido"
        case .pixelate: return "Pixelado"
        case .gaussian: return "Desenfoque"
        }
    }
}

/// Curated Apple-inspired annotation color palette.
public enum AnnotationColor: String, CaseIterable, Identifiable, Sendable, Equatable, Codable {
    case red
    case orange
    case yellow
    case green
    case blue
    case white
    case black

    public var id: String { rawValue }

    public var rgba: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        switch self {
        case .red:    return (1.00, 0.23, 0.19, 1.0) // System Red
        case .orange: return (1.00, 0.58, 0.00, 1.0) // System Orange
        case .yellow: return (1.00, 0.84, 0.04, 1.0) // System Yellow
        case .green:  return (0.20, 0.78, 0.35, 1.0) // System Green
        case .blue:   return (0.04, 0.52, 1.00, 1.0) // System Blue
        case .white:  return (1.00, 1.00, 1.00, 1.0)
        case .black:  return (0.11, 0.11, 0.12, 1.0)
        }
    }

    public var cgColor: CGColor {
        let c = rgba
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}

/// Preset stroke widths in logical display points.
public enum StrokeWidth: String, CaseIterable, Identifiable, Sendable, Equatable, Codable {
    case thin
    case medium
    case thick

    public var id: String { rawValue }

    public var pointWidth: CGFloat {
        switch self {
        case .thin: return 2.5
        case .medium: return 4.5
        case .thick: return 7.5
        }
    }

    public var label: String {
        switch self {
        case .thin: return "S"
        case .medium: return "M"
        case .thick: return "L"
        }
    }
}

/// Geometry of a single annotation.
///
/// **Coordinate Convention:**
/// All points are in **top-left origin logical points** relative to the captured display's
/// full size (`0...screenFrame.width`, `0...screenFrame.height`). This matches SwiftUI's
/// coordinate space directly and lets annotations stay anchored to screen content even if
/// the user resizes the selection rectangle afterward.
public enum AnnotationKind: Equatable, Sendable {
    case rectangle(origin: CGPoint, end: CGPoint)
    case arrow(start: CGPoint, end: CGPoint)
    case pen(points: [CGPoint])
    case highlighter(points: [CGPoint])
    case step(center: CGPoint, number: Int)
    case text(origin: CGPoint, content: String, fontSize: CGFloat)
    case blur(origin: CGPoint, end: CGPoint, style: BlurStyle)

    /// Maximum sanitized text length allowed for `.text` annotations (grapheme clusters).
    public static let maxTextLength = 240
    /// Hard cap on Unicode scalars to neutralize combining-mark ("Zalgo") layout DoS attacks.
    public static let maxTextScalarCount = 480

    /// Strips C0/C1 controls, Unicode Bidi spoofing controls, and line/paragraph separators,
    /// then enforces strict scalar and grapheme caps to keep CoreText/SwiftUI layout safe.
    public static func sanitizeText(_ raw: String) -> String {
        var keptScalars = String.UnicodeScalarView()
        keptScalars.reserveCapacity(min(raw.unicodeScalars.count, maxTextScalarCount))

        for scalar in raw.unicodeScalars {
            let v = scalar.value
            // Reject C0/C1 control characters and DEL
            if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) || scalar.properties.generalCategory == .control {
                continue
            }
            // Reject Unicode Bidi override/isolate controls (Trojan Source / visual spoofing)
            if (v >= 0x202A && v <= 0x202E)
                || (v >= 0x2066 && v <= 0x2069)
                || v == 0x200E || v == 0x200F || v == 0x061C
            {
                continue
            }
            // Reject Unicode line/paragraph separators to keep single-line preview == export
            if v == 0x2028 || v == 0x2029 {
                continue
            }

            keptScalars.append(scalar)
            if keptScalars.count >= maxTextScalarCount {
                break
            }
        }

        let cleaned = String(keptScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= maxTextLength {
            return cleaned
        }
        return String(cleaned.prefix(maxTextLength))
    }

    /// Helper computing a normalized non-negative `CGRect` from two arbitrary corner points.
    public static func normalizedRect(from p1: CGPoint, to p2: CGPoint) -> CGRect {
        CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }
}

/// A single immutable annotation placed on the screenshot.
public struct AnnotationItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var kind: AnnotationKind
    public var color: AnnotationColor
    public var strokeWidth: StrokeWidth

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: AnnotationColor = .red,
        strokeWidth: StrokeWidth = .medium
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.strokeWidth = strokeWidth
    }
}

/// Immutable frozen screenshot of a single display.
/// `CGImage` is immutable and thread-safe across CoreGraphics APIs.
public struct CapturedDisplay: @unchecked Sendable {
    public let image: CGImage
    public let displayID: CGDirectDisplayID
    /// AppKit global screen frame in points (origin at bottom-left of primary screen).
    public let screenFrame: CGRect
    /// Pixel-to-point ratio (`CGFloat(image.width) / screenFrame.width`, typically 2.0 on Retina).
    public let scaleFactor: CGFloat

    public init(
        image: CGImage,
        displayID: CGDirectDisplayID,
        screenFrame: CGRect,
        scaleFactor: CGFloat
    ) {
        self.image = image
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.scaleFactor = scaleFactor
    }

    public var logicalSize: CGSize {
        screenFrame.size
    }
}

/// Typed capture failures for clean user messaging.
public enum ScreenCaptureError: LocalizedError, Sendable {
    case permissionDenied
    case noActiveDisplay
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Snipr necesita permiso de Grabación de Pantalla en Ajustes del Sistema > Privacidad y seguridad."
        case .noActiveDisplay:
            return "No se encontró una pantalla activa para capturar."
        case .captureFailed(let detail):
            return "No se pudo capturar la pantalla: \(detail)"
        }
    }
}

/// Presentation framing applied to the flattened screenshot on export/copy.
///
/// - `compact`: Default sleek opaque dark-graphite frame (16pt margin, 12pt curved corners,
///   soft shadow) — zero white corner artifacts in WhatsApp, Teams, Slack, or JPEG apps.
/// - `graphite` / `pearl` / `ocean`: Wider 28pt architectural presentation cards.
/// - `rounded`: Clean 12pt macOS curved corners with transparent outer pixels (for PNG-alpha
///   apps such as Figma, Keynote, and Notion).
/// - `none`: Classic sharp-corner crop with zero padding.
public enum PresentationStyle: String, CaseIterable, Identifiable, Sendable, Codable {
    case compact
    case graphite
    case pearl
    case ocean
    case rounded
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "Marco"
        case .graphite: return "Grafito"
        case .pearl: return "Claro"
        case .ocean: return "Océano"
        case .rounded: return "Curvo PNG"
        case .none: return "Clásico"
        }
    }

    public var isEnabled: Bool {
        self != .none
    }

    /// Logical corner radius in display points.
    public var cornerRadius: CGFloat {
        self == .none ? 0.0 : 12.0
    }

    /// Logical outer backdrop padding in display points.
    public var padding: CGFloat {
        switch self {
        case .none, .rounded:
            return 0.0
        case .compact:
            return 16.0
        case .graphite, .pearl, .ocean:
            return 28.0
        }
    }

    /// Cycles cleanly through presentation styles when pressing `M`.
    public var nextStyle: PresentationStyle {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .compact }
        return all[(idx + 1) % all.count]
    }
}

/// Persisted user preferences for fast, frictionless exports.
public struct CapturePreferences: Equatable, Sendable {
    public var defaultFormat: ExportFormat
    public var compressionQuality: Double
    public var blurStyle: BlurStyle
    public var presentationStyle: PresentationStyle
    public var showCursorInCapture: Bool
    /// Last directory explicitly selected by the user for saving (used by `⌘S` and Quick Save `⇧⌘S`).
    public var lastSaveDirectoryPath: String?
    /// Customizable global capture shortcut (defaults to `⌘⇧2`).
    public var captureHotkey: CaptureHotkey

    public init(
        defaultFormat: ExportFormat = .png,
        compressionQuality: Double = 0.9,
        blurStyle: BlurStyle = .solid,
        presentationStyle: PresentationStyle = .compact,
        showCursorInCapture: Bool = false,
        lastSaveDirectoryPath: String? = nil,
        captureHotkey: CaptureHotkey = .defaultCapture
    ) {
        self.defaultFormat = defaultFormat
        self.compressionQuality = compressionQuality.isFinite
            ? min(max(compressionQuality, 0.5), 1.0)
            : 0.9
        self.blurStyle = blurStyle
        self.presentationStyle = presentationStyle
        self.showCursorInCapture = showCursorInCapture
        self.lastSaveDirectoryPath = lastSaveDirectoryPath
        self.captureHotkey = captureHotkey.isValid ? captureHotkey : .defaultCapture
    }

    private enum Keys {
        static let defaultFormat = "Snipr.defaultFormat"
        static let compressionQuality = "Snipr.compressionQuality"
        static let blurStyle = "Snipr.blurStyle"
        static let presentationStyle = "Snipr.presentationStyle"
        static let showCursor = "Snipr.showCursorInCapture"
        static let lastSaveDirectoryPath = "Snipr.lastSaveDirectoryPath"
        static let captureHotkeyKeyCode = "Snipr.captureHotkeyKeyCode"
        static let captureHotkeyModifiers = "Snipr.captureHotkeyModifiers"
    }

    public static func load(from defaults: UserDefaults = .standard) -> CapturePreferences {
        let format = defaults.string(forKey: Keys.defaultFormat)
            .flatMap(ExportFormat.init(rawValue:)) ?? .png
        let quality = defaults.object(forKey: Keys.compressionQuality) != nil
            ? defaults.double(forKey: Keys.compressionQuality)
            : 0.9
        let blur = defaults.string(forKey: Keys.blurStyle)
            .flatMap(BlurStyle.init(rawValue:)) ?? .solid
        let presentation = defaults.string(forKey: Keys.presentationStyle)
            .flatMap(PresentationStyle.init(rawValue:)) ?? .compact
        let showCursor = defaults.bool(forKey: Keys.showCursor)
        let lastDir = defaults.string(forKey: Keys.lastSaveDirectoryPath)

        let hotkey: CaptureHotkey
        if defaults.object(forKey: Keys.captureHotkeyKeyCode) != nil,
           defaults.object(forKey: Keys.captureHotkeyModifiers) != nil
        {
            let rawCode = defaults.integer(forKey: Keys.captureHotkeyKeyCode)
            let rawMods = defaults.integer(forKey: Keys.captureHotkeyModifiers)
            if rawCode >= 0, rawMods >= 0 {
                let candidate = CaptureHotkey(
                    keyCode: UInt32(rawCode),
                    carbonModifiers: UInt32(rawMods)
                )
                hotkey = candidate.isValid ? candidate : .defaultCapture
            } else {
                hotkey = .defaultCapture
            }
        } else {
            hotkey = .defaultCapture
        }

        return CapturePreferences(
            defaultFormat: format,
            compressionQuality: quality,
            blurStyle: blur,
            presentationStyle: presentation,
            showCursorInCapture: showCursor,
            lastSaveDirectoryPath: lastDir,
            captureHotkey: hotkey
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(defaultFormat.rawValue, forKey: Keys.defaultFormat)
        defaults.set(compressionQuality, forKey: Keys.compressionQuality)
        defaults.set(blurStyle.rawValue, forKey: Keys.blurStyle)
        defaults.set(presentationStyle.rawValue, forKey: Keys.presentationStyle)
        defaults.set(showCursorInCapture, forKey: Keys.showCursor)
        if let lastSaveDirectoryPath, !lastSaveDirectoryPath.isEmpty {
            defaults.set(lastSaveDirectoryPath, forKey: Keys.lastSaveDirectoryPath)
        } else {
            defaults.removeObject(forKey: Keys.lastSaveDirectoryPath)
        }
        let safeHotkey = captureHotkey.isValid ? captureHotkey : .defaultCapture
        defaults.set(Int(safeHotkey.keyCode), forKey: Keys.captureHotkeyKeyCode)
        defaults.set(Int(safeHotkey.carbonModifiers), forKey: Keys.captureHotkeyModifiers)
    }
}
