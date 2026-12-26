# Guía de Swift 6 usando Snipr

Notas prácticas para estudiar Swift 6 leyendo el código real de Snipr. Cada sección apunta a los archivos exactos del repositorio (`Sources/SniprCore/`, `Sources/Snipr/` y `Tests/SniprTests/`).

## Cómo está dividido el proyecto (`Package.swift`)

- **`SniprCore` (`Sources/SniprCore/`):** librería sin SwiftUI. Contiene modelos, captura, renderizado, OCR, exportación, hotkeys e inicio automático. Al no depender de vistas, compila rápido y se prueba con tests determinísticos.
- **`Snipr` (`Sources/Snipr/`):** ejecutable macOS que conecta `SniprCore` con AppKit (`NSPanel`, `NSStatusItem`, `NSVisualEffectView`) y SwiftUI (`Canvas`, `@Observable`).
- **`SniprTests` (`Tests/SniprTests/`):** 40 pruebas en **Swift Testing** (`swift test --disable-xctest --enable-swift-testing`).

---

## 1. Value Types (`struct`, `enum`) vs. Reference Types (`class`)

Archivos:
- `Sources/SniprCore/Models/Annotation.swift`
- `Sources/SniprCore/Models/AnnotationHistory.swift`
- `Sources/SniprCore/Models/StrokeSimplifier.swift`

En Swift conviene modelar datos con `struct` y `enum`, y usar `class` solo cuando necesitas identidad compartida, herencia de AppKit (`NSPanel`, `NSObject`) o estado reactivo (`@Observable`).

### Enums con valores asociados (`AnnotationKind`)
En `Annotation.swift`, cada tipo de anotación lleva únicamente los datos que necesita:

```swift
public enum AnnotationKind: Equatable, Sendable {
    case rectangle(origin: CGPoint, end: CGPoint)
    case arrow(start: CGPoint, end: CGPoint)
    case pen(points: [CGPoint])
    case highlighter(points: [CGPoint])
    case step(center: CGPoint, number: Int)
    case text(origin: CGPoint, content: String, fontSize: CGFloat)
    case blur(origin: CGPoint, end: CGPoint, style: BlurStyle)
}
```

Al agregar un nuevo `case`, el compilador señala todos los `switch` incompletos en `AnnotationRenderer.swift`, `OverlaySession.swift` y `SelectionAndCanvasView.swift`.

### Encapsulación en structs (`AnnotationHistory`)
`AnnotationHistory` usa `public private(set) var items` y métodos `mutating` (`push`, `undo`, `redo`, `clear`). Nadie fuera del struct puede romper el invariante entre `items` y `redoStack`, y al ser un tipo por valor no puede crear ciclos de retención.

### Algoritmos puros en tipos sin estado (`StrokeSimplifier`)
`StrokeSimplifier` está declarado como un `enum` sin casos (el patrón estándar en Swift para namespaces que no pueden instanciarse). Implementa Ramer–Douglas–Peucker con una pila explícita `[(start: Int, end: Int)]` para evitar desbordamiento de pila en trazos largos y compara distancias al cuadrado para no llamar a `sqrt` en el bucle interno.

---

## 2. Protocolos, extensiones por defecto y errores tipados

Archivo: `Sources/SniprCore/Models/Protocols.swift`

Los servicios se definen mediante contratos pequeños que heredan de `Sendable`:
- `ScreenCapturing`
- `AnnotationRendering`
- `ImageExporting`
- `TextRecognizing`
- `LaunchAtLoginManaging` (en `Sources/SniprCore/System/LaunchAtLoginManager.swift`)

Observa el uso de `public extension` en `Protocols.swift` (por ejemplo `AnnotationRendering.render` sin `presentationStyle`, o `ImageExporting.encode` sin `scaleFactor`): permite evolucionar una firma agregando parámetros nuevos sin romper los callers ni los tests existentes.

Los errores (`RenderError`, `ExportError`, `ScreenCaptureError`, `OCRError`) conforman `LocalizedError` para separar la lógica del mensaje mostrado al usuario.

---

## 3. Concurrencia estricta en Swift 6

Archivos:
- `Sources/SniprCore/Capture/ScreenCaptureService.swift`
- `Sources/SniprCore/Hotkeys/GlobalHotkeyManager.swift`
- `Sources/SniprCore/Rendering/AnnotationRenderer.swift`
- `Sources/Snipr/App/AppDelegate.swift`

En Swift 6 el compilador rechaza condiciones de carrera en tiempo de compilación. En Snipr aparecen cuatro patrones reales:

1. **Aislamiento en `@MainActor` (`AppDelegate`, `GlobalHotkeyManager`, `OverlaySession`):** todo lo que toca AppKit, SwiftUI o Carbon HIToolbox vive en `@MainActor`.
2. **Trabajo pesado fuera del hilo principal (`Task.detached`):** en `AppDelegate.copyFlattened`, `saveFlattened`, `quickSaveFlattened` y `extractTextOCR`, el renderizado (`CoreGraphics`/`CoreImage`), la codificación (`ImageIO`), el OCR (`Vision`) y la escritura en disco se ejecutan en `Task.detached(priority: .userInitiated)` para no congelar la interfaz; solo la escritura final a `NSPasteboard` y el toast vuelven a `@MainActor`.
3. **Callbacks heredados de AppKit (`relaunchSelf`):** `NSWorkspace.shared.openApplication(..., completionHandler:)` invoca su closure en una cola de fondo (`com.apple.launchservices.open-queue`), lo que dispara un fallo de aislamiento en Swift 6 si se escribe dentro de un método `@MainActor`. Usar la sobrecarga `async` (`try? await NSWorkspace.shared.openApplication(...)`) resuelve el puente de forma segura.
4. **Uso acotado de `@unchecked Sendable`:**
   - `CapturedDisplay`: envuelve un `CGImage`, que es inmutable y thread-safe.
   - `AnnotationRenderer`: protege un `CIContext?` perezoso dentro de `OSAllocatedUnfairLock<SendableCIContext?>` (Apple documenta `CIContext` como thread-safe).

---

## 4. Interoperabilidad con C y frameworks de macOS

### Carbon sin punteros `Unmanaged` (`GlobalHotkeyManager.swift`)
Un callback de C (`EventHandlerUPP`) no puede capturar `self`. En lugar de pasar `Unmanaged.passUnretained(self)` en `userData` (que puede producir un *use-after-free* si el objeto se libera en otro hilo), `GlobalHotkeyManager` pasa `nil` y guarda un `WeakBox` en un diccionario `@MainActor` indexado por un `UInt32` único (`EventHotKeyID.id`). Si el objeto ya se destruyó, el callback simplemente recibe `nil`.

### Ejes de coordenadas en `CoreGraphics` y `CoreText` (`AnnotationRenderer.swift`)
- SwiftUI y `CGImage.cropping(to:)` tienen origen **arriba-izquierda**.
- `CGContext` y `CIImage` tienen origen **abajo-izquierda**.

`AnnotationRenderer` alinea ambos mundos en dos pasos:
1. Para trazos vectoriales, invierte el `CGContext` una vez (`translate(0, h)` → `scale(sx, -sy)` → `translate(-cropOrigin)`).
2. Al dibujar glifos con `CoreText` (`.step` y `.text`), revierte localmente el eje Y (`scale(1, -1)` + `textMatrix = .identity`) para que el texto no quede invertido.

### `CoreImage` por ROI y `Accelerate` (`vImage`)
En `makeCoreImageBlurredPatch`, en vez de envolver toda la captura en un `CIImage`, se recorta primero una región de interés (ROI) con margen de `2×` o `3×` el radio del filtro. Si la GPU no está disponible, `makeCPUBlurredPatch` usa `vImageBoxConvolve_ARGB8888` (instrucciones SIMD ARM NEON) con `kvImageEdgeExtend`.

### POSIX seguro y portapapeles perezoso (`ImageExporter.swift`)
- `writeExclusively` valida cada componente del path contra symlinks, fija el directorio con `open(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW)` y crea el archivo con `openat(..., O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)`.
- `writeClipboardPNG` escribe el PNG al instante y registra `LazyTIFFPasteboardProvider` (`NSPasteboardItemDataProvider`) para generar TIFF LZW solo si alguna app receptora lo solicita, liberando los bytes en `pasteboardFinishedWithDataProvider`.

### OCR en memoria (`TextRecognitionService.swift`)
`VisionTextRecognitionService` ejecuta `VNRecognizeTextRequest` (`.accurate`) directamente sobre `VNImageRequestHandler(cgImage:options:[:])` sin crear archivos temporales ni usar red.

---

## 5. Híbrido AppKit + SwiftUI

Archivos: `Sources/Snipr/App/` y `Sources/Snipr/Overlay/`

- **`SniprApp.swift`:** punto de entrada `@main` sin depender de Xcode, con `.setActivationPolicy(.accessory)` (sin ícono en el Dock) y guardia de instancia única usando `DistributedNotificationCenter` para reabrir el menú cuando haces doble clic en `Snipr.app`.
- **`CaptureOverlayController.swift`:** `OverlayPanel: NSPanel` a nivel `.screenSaver` con `constrainFrameRect` sobreescrito, `hosting.safeAreaRegions = []` y `hosting.sizingOptions = []` para clavar el overlay 1:1 incluso en MacBooks con *notch*.
- **`SelectionAndCanvasView.swift`:**
  - Divide los trazos en `committedAnnotationCanvas` y `draftAnnotationCanvas` para que dibujar a 120 Hz no redibuje todo el historial.
  - Orden crítico de modificadores en SwiftUI: en `resizeHandleView`, `.gesture(...)` y `.onHover(...)` van **antes** de `.offset(...)` (nunca después de `.position(...)`, porque `.position` expande el área de hit-testing a toda la pantalla).
- **`ToastHUDWindow.swift`:** implementado 100% en AppKit (`NSVisualEffectView` + `NSTextField`) para no inicializar el runtime de SwiftUI durante el arranque en segundo plano.

---

## 6. Swift Testing

Archivos: `Tests/SniprTests/`

La suite usa el framework nativo **Swift Testing** (`@Suite`, `@Test`, `#expect`, `#require`):
- `AnnotationHistoryTests.swift`: invariantes de pila undo/redo.
- `AnnotationRendererTests.swift`: recorte Retina 2x, ausencia de inversión en eje Y, censura sólida irreversible, blur/pixelado, bordes curvos transparentes, marcos de presentación, pasos, texto y sanitización Bidi/Zalgo.
- `ImageExporterTests.swift`: firmas binarias (PNG, JPEG, HEIC, TIFF), 144 DPI, validación contra symlinks ancestros y escritura exclusiva `0600`.
- `TextRecognitionServiceTests.swift`: prueba end-to-end de renderizado `CoreText` + reconocimiento offline con `Vision`, y verificación de que el texto censurado con `Sólido` no se extrae.
- `StrokeSimplifierTests.swift`: simplificación colineal, preservación de esquinas y estabilidad iterativa en 5,000 puntos.

---

## 7. Ideas para seguir practicando sobre Snipr

Cuatro funcionalidades aún no implementadas, ordenadas de menor a mayor complejidad:

1. **Atajo global personalizable:** guardar `hotkeyKeyCode` y `hotkeyModifiers` en `CapturePreferences` y agregar un grabador de atajo en `MenuBarView` que llame a `GlobalHotkeyManager.registerHotkey(...)`.
2. **Pin flotante (`⌘P`):** abrir un `NSPanel` movible (`.floating`) mostrando la imagen aplanada con zoom por scroll y cierre con `Esc` o doble clic.
3. **Captura de ventana con `Espacio`:** consultar `shareableContent.windows` en `ScreenCaptureService`, resaltar el rectángulo de la ventana bajo el cursor en `SelectionAndCanvasView` y recortarla limpia al hacer clic.
4. **Clips cortos de región (MP4 / GIF):** crear un módulo aislado con `SCStream` + `AVAssetWriter` (VideoToolbox por hardware) para grabar una región sin subir consumo cuando no está activo.

### Referencias oficiales
- [The Swift Programming Language (Swift 6)](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/)
- [Migrating to Swift 6](https://www.swift.org/migration/documentation/migrationguide/)
- [Swift Testing](https://developer.apple.com/documentation/testing)
- [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)
