# Guía Práctica de Swift 6 con Snipr

> **Aprende Swift moderno leyendo y evolucionando tu propia aplicación nativa de macOS.**

La forma más rápida de dominar un lenguaje no es memorizar sintaxis aislada, sino estudiar decisiones reales de ingeniería en un proyecto que ya funciona y que tú mismo usas todos los días. **Snipr** es un laboratorio ideal porque, en menos de 20 archivos y sin una sola dependencia externa, recorre desde fundamentos del sistema de tipos de Swift hasta concurrencia estricta en Swift 6, interoperabilidad con C, gráficos con CoreGraphics/CoreImage y arquitectura híbrida AppKit + SwiftUI.

---

## Cómo usar esta guía

1. **Lee en orden progresivo** (Módulo 1 → Módulo 6). Cada módulo construye sobre el anterior.
2. **Abre los archivos reales al lado** mientras lees. Todas las rutas son relativas a la raíz del repositorio (`Snipr/`).
3. **Observa el límite entre módulos en `Package.swift`:**
   - `SniprCore` (`Sources/SniprCore/`) contiene lógica pura, modelos y servicios del sistema **sin SwiftUI**. Esto permite compilarla rápido y probarla con pruebas unitarias determinísticas.
   - `Snipr` (`Sources/Snipr/`) es el ejecutable macOS que conecta `SniprCore` con ventanas, barra de menús y vistas SwiftUI.
   - `SniprTests` (`Tests/SniprTests/`) valida `SniprCore` con **Swift Testing**.
4. **Termina implementando uno de los retos** del Módulo 7 para afianzar lo aprendido escribiendo tu propio código Swift 6.

---

## Módulo 1: Value Types (`struct`, `enum` con valores asociados) vs. Reference Types (`class`)

**Archivos clave:**
- `Sources/SniprCore/Models/Annotation.swift`
- `Sources/SniprCore/Models/AnnotationHistory.swift`

### Conceptos que verás en acción

En Swift, la regla de oro es **empezar por tipos por valor (`struct` y `enum`)** y reservar las clases (`class`) únicamente cuando necesitas identidad compartida, herencia (por ejemplo `NSObject` / `NSPanel`) o estado mutable compartido por la UI (`@Observable`).

#### 1. `enum` con valores crudos (*raw values*) y propiedades computadas
Abre `Sources/SniprCore/Models/Annotation.swift` y observa `ExportFormat`, `AnnotationTool`, `BlurStyle`, `AnnotationColor` y `StrokeWidth`:

```swift
public enum ExportFormat: String, CaseIterable, Identifiable, Sendable, Codable {
    case png, jpeg, heic, tiff
    public var id: String { rawValue }
    public var supportsLossyQuality: Bool { ... }
}
```

Fíjate en cuatro protocolos estándar que el compilador sintetiza casi gratis:
- `CaseIterable`: permite iterar sobre `ExportFormat.allCases` en `Picker` y `Menu` sin mantener listas duplicadas a mano.
- `Identifiable`: le da a SwiftUI un `id` estable para `ForEach`.
- `Codable` + `String`: permite guardar y restaurar preferencias en `UserDefaults` (`CapturePreferences.load()` y `save()`) sin cadenas mágicas propensas a errores tipográficos.
- `Sendable`: garantiza que el tipo puede cruzar hilos de concurrencia con seguridad en Swift 6.

#### 2. `enum` con valores asociados (*Algebraic Data Types*)
En `Annotation.swift`, mira `AnnotationKind`:

```swift
public enum AnnotationKind: Equatable, Sendable {
    case rectangle(origin: CGPoint, end: CGPoint)
    case arrow(start: CGPoint, end: CGPoint)
    case pen(points: [CGPoint])
    case highlighter(points: [CGPoint])
    case blur(origin: CGPoint, end: CGPoint, style: BlurStyle)
}
```

En lugar de crear una jerarquía compleja de clases (`Shape` → `RectangleShape`, `ArrowShape`, `BlurShape`), un `enum` con valores asociados modela **exactamente** los datos que necesita cada variante. Cuando haces un `switch` en `AnnotationRenderer.swift` o `SelectionAndCanvasView.swift`, el compilador te **obliga** a cubrir todos los casos (exhaustividad). Si mañana agregas `case text(...)`, Swift te marcará cada archivo que debes actualizar.

#### 3. `struct` mutating y encapsulación con `private(set)`
Abre `Sources/SniprCore/Models/AnnotationHistory.swift`:

```swift
public struct AnnotationHistory: Equatable, Sendable {
    public private(set) var items: [AnnotationItem]
    private var redoStack: [AnnotationItem]

    public mutating func push(_ item: AnnotationItem) { ... }

    @discardableResult
    public mutating func undo() -> Bool { ... }
}
```

- **`private(set)`**: cualquier archivo puede leer `history.items`, pero nadie puede mutar el arreglo saltándose la lógica de `push`, `undo` o `redo`.
- **`mutating`**: deja explícito en la firma qué métodos modifican el valor.
- **`@discardableResult`**: permite llamar `session.history.undo()` sin warning cuando no te interesa el `Bool` devuelto, y a la vez capturar el `Bool` en `AnnotationHistoryTests.swift` para verificar el comportamiento.
- **Cero ciclos de retención**: al ser un `struct`, `AnnotationHistory` nunca puede crear un *retain cycle* en memoria.

### Para practicar
- Compara `AnnotationItem` (`struct`) con `OverlaySession` (`final class`). Pregúntate: *¿por qué `OverlaySession` necesita ser `class` y `AnnotationItem` funciona mejor como `struct`?*

---

## Módulo 2: Protocolos e Inyección de Dependencias

**Archivos clave:**
- `Sources/SniprCore/Models/Protocols.swift`
- `Sources/Snipr/App/AppDelegate.swift`

### Conceptos que verás en acción

Swift es un lenguaje orientado a protocolos (*Protocol-Oriented Programming*). En lugar de acoplar tu aplicación a implementaciones concretas, defines **contratos** pequeños y enfocados.

#### 1. Contratos de servicios en `Protocols.swift`
Observa los tres protocolos principales de Snipr:

```swift
public protocol ScreenCapturing: Sendable {
    func captureActiveDisplay(showsCursor: Bool) async throws -> CapturedDisplay
    func hasScreenRecordingPermission() -> Bool
    func requestScreenRecordingPermission()
}

public protocol AnnotationRendering: Sendable {
    func render(
        baseImage: CGImage,
        displaySize: CGSize,
        cropRect: CGRect,
        annotations: [AnnotationItem]
    ) throws -> CGImage
}

public protocol ImageExporting: Sendable {
    func encode(_ image: CGImage, format: ExportFormat, quality: Double) throws -> Data
    @MainActor func copyToClipboard(_ image: CGImage) -> Bool
    func suggestedFilename(format: ExportFormat, date: Date) -> String
}
```

Observa detalles muy idiomáticos de Swift 6 aquí:
- Los tres protocolos heredan de **`Sendable`**, obligando a cualquier implementación a ser segura entre hilos.
- En `ImageExporting`, únicamente `copyToClipboard` está anotado con **`@MainActor`** (porque `NSPasteboard` pertenece a AppKit), mientras `encode` puede ejecutarse en cualquier hilo sin bloquear la interfaz.
- Los errores están fuertemente tipados con `enum` que conforman **`LocalizedError`** (`RenderError`, `ExportError`, `ScreenCaptureError`), centralizando los mensajes amigables en español para el usuario.

#### 2. Orquestación en `AppDelegate.swift`
Abre `Sources/Snipr/App/AppDelegate.swift` (líneas 11–16):

```swift
private let captureService = ScreenCaptureKitService()
private let renderer = AnnotationRenderer()
private let exporter = ImageExporter()
private let hotkeyManager = GlobalHotkeyManager()
```

Hoy `AppDelegate` instancia las implementaciones concretas directamente. Gracias a que `ScreenCaptureKitService`, `AnnotationRenderer` y `ImageExporter` conforman los protocolos de `Protocols.swift`, el paso natural hacia **Inyección de Dependencias** consiste en declarar sus tipos como `any ScreenCapturing`, `any AnnotationRendering`, `any ImageExporting` e inyectarlos por `init(...)` con valores por defecto. Así podrías probar flujos completos de `AppDelegate` con *mocks* en memoria sin tocar la pantalla real ni el portapapeles del sistema.

---

## Módulo 3: Concurrencia moderna en Swift 6 (`async/await`, `@MainActor`, `Sendable`, `@unchecked Sendable`)

**Archivos clave:**
- `Sources/SniprCore/Capture/ScreenCaptureService.swift`
- `Sources/SniprCore/Hotkeys/GlobalHotkeyManager.swift`
- `Sources/SniprCore/Rendering/AnnotationRenderer.swift`
- `Sources/SniprCore/Models/Annotation.swift`
- `Sources/Snipr/App/AppDelegate.swift`

### Conceptos que verás en acción

Swift 6 activa por defecto la **comprobación estricta de concurrencia en tiempo de compilación** (*complete concurrency checking*). Si dos hilos pudieran leer y escribir el mismo estado mutable sin sincronización, **el código ni siquiera compila**.

#### 1. `async/await` y saltos de aislamiento al `@MainActor`
Mira `ScreenCaptureKitService.captureActiveDisplay` en `Sources/SniprCore/Capture/ScreenCaptureService.swift`:
- La clase no está aislada al `@MainActor`, de modo que la captura pesada (`SCShareableContent.excludingDesktopWindows` y `SCScreenshotManager.captureImage`) corre fuera del hilo principal sin congelar la UI.
- Cuando necesita consultar AppKit (`NSEvent.mouseLocation`, `NSScreen.screens`), llama a métodos privados marcados con `@MainActor` (`resolveActiveScreen()`, `screenMetadata(for:)`) usando **`await`**. Swift inserta automáticamente el cambio seguro al hilo principal y vuelve al executor concurrente al terminar.
- Nota también `@preconcurrency import ScreenCaptureKit` en la línea 6: le dice al compilador cómo tratar APIs de Apple cuyo SDK aún tiene anotaciones heredadas previas a Swift 6.

#### 2. Patrones esenciales en `AppDelegate.swift`
Revisa `startCapture()` en `Sources/Snipr/App/AppDelegate.swift` (líneas 118–157):
- **`Task { @MainActor [weak self] in ... }`**: lanza trabajo asíncrono desde una acción síncrona (botón o hotkey) manteniendo el aislamiento en el hilo principal y evitando retener `self` si la app se cierra.
- **`defer { self.state.isCapturing = false }`**: garantiza que la bandera `isCapturing` vuelva a `false` **en todos los caminos de salida** (éxito, error de permiso o excepción inesperada). Sin `defer`, un error podría dejar el botón "Capturando…" bloqueado para siempre.
- **`try? await Task.sleep(for: .milliseconds(90))`**: espera estructurada y no bloqueante (nunca uses `Thread.sleep` en el hilo principal) para que el `NSPopover` termine de cerrarse antes de tomar la foto.

#### 3. Cuándo usar `@unchecked Sendable` vs. `@MainActor`
En Swift 6 verás dos decisiones complementarias en Snipr — cada una enseña una lección clave de ingeniería:

1. **`CapturedDisplay` (`Annotation.swift`):** envuelve un `CGImage`. Como `CGImage` es inmutable por diseño en CoreGraphics, declararlo `@unchecked Sendable` es un contrato sólido.
2. **`AnnotationRenderer` (`AnnotationRenderer.swift`):** guarda un `CIContext` creado de forma perezosa protegido con `OSAllocatedUnfairLock<CIContext?>`, y Apple garantiza que `CIContext` es *thread-safe*.
3. **`GlobalHotkeyManager` (`GlobalHotkeyManager.swift`):** en lugar de usar `NSLock` + `@unchecked Sendable`, está aislado directamente a **`@MainActor`** (porque Carbon HIToolbox solo opera en el hilo principal) y usa un registro estático de referencias débiles (`WeakBox`) indexado por ID en vez de punteros crudos `Unmanaged` — eliminando estructuralmente cualquier riesgo de *Use-After-Free*.

---

## Módulo 4: Interoperabilidad con C y frameworks del sistema (`Carbon`, `ScreenCaptureKit`, `CoreGraphics`, `CoreImage`, `ImageIO`)

**Archivos clave:**
- `Sources/SniprCore/Hotkeys/GlobalHotkeyManager.swift`
- `Sources/SniprCore/Capture/ScreenCaptureService.swift`
- `Sources/SniprCore/Rendering/AnnotationRenderer.swift`
- `Sources/SniprCore/Export/ImageExporter.swift`

### Conceptos que verás en acción

Swift brilla en macOS porque puede llamar directamente a frameworks en C y Objective-C con rendimiento nativo y sin capas puente lentas.

#### 1. Callbacks de C seguros sin punteros crudos (`WeakBox` Registry) en `Carbon`
Abre `Sources/SniprCore/Hotkeys/GlobalHotkeyManager.swift`:

```swift
InstallEventHandler(
    GetApplicationEventTarget(),
    Self.carbonEventCallback,
    1,
    &eventType,
    nil,
    &newEventHandlerRef
)
```

Un callback de C (`EventHandlerUPP`) **no puede capturar contexto de Swift** (no puede capturar `self`). En vez de pasar un puntero crudo `Unmanaged.passUnretained(self)` (que puede causar un *Use-After-Free* si el objeto se libera antes de cancelar el registro en otro hilo), Snipr asigna un `UInt32` único (`EventHotKeyID.id`) y busca el manager en un diccionario `@MainActor` de referencias débiles (`WeakBox`). Si el manager ya se destruyó, el callback simplemente ve `nil` de forma 100% segura.

#### 2. `ScreenCaptureKit`: excluir tu propia app
En `Sources/SniprCore/Capture/ScreenCaptureService.swift` (líneas 54–67):
- `SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)` obtiene las pantallas y aplicaciones visibles.
- `ownRunningApplications` filtra por `processID` y `bundleIdentifier` para pasar `excludingApplications` al `SCContentFilter`. Así Snipr nunca se captura a sí mismo.
- `SCStreamConfiguration` configura dimensiones físicas exactas (`width * scaleFactor`, `height * scaleFactor`), `kCVPixelFormatType_32BGRA` y espacio de color `CGColorSpace.sRGB`.

#### 3. `CoreGraphics`: el eterno reto del eje Y invertido
Esta es una de las joyas técnicas del repositorio. Abre `Sources/SniprCore/Rendering/AnnotationRenderer.swift` (líneas 50–118):
- **SwiftUI** y **`CGImage.cropping(to:)`** tienen origen arriba-izquierda (*top-left*).
- **`CGContext`** y **`CIImage`** tienen origen abajo-izquierda (*bottom-left*).

Para dibujar las anotaciones con exactamente las mismas coordenadas que SwiftUI sin recalcular cada punto a mano, Snipr aplica una matriz afín de 3 pasos en `CGContext`:

```swift
context.saveGState()
context.translateBy(x: 0, y: CGFloat(targetHeight))
context.scaleBy(x: scaleX, y: -scaleY)
context.translateBy(x: -effectiveCropOrigin.x, y: -effectiveCropOrigin.y)
drawVectorAnnotation(item, in: context)
context.restoreGState()
```

Además, calcula `effectiveCropOrigin = pixelCropRect.min / scale` para que el recorte raster (en píxeles enteros) y las líneas vectoriales coincidan sin deriva de subpíxel en pantallas Retina.

#### 4. `CoreImage` + fallback en CPU con memoria segura
En el mismo `AnnotationRenderer.swift` (líneas 255–380):
- `makeCoreImageBlurredPatch` aplica `CIFilter.pixellate()` o `CIFilter.gaussianBlur()` sobre `ciInput.clampedToExtent()`. **¿Por qué `clampedToExtent()`?** Porque sin extender infinitamente los bordes, el desenfoque mezclaría píxeles transparentes fuera del borde de la imagen y produciría halos oscuros.
- `makeCPUBlurredPatch` demuestra cómo trabajar con píxeles crudos en Swift usando `[UInt8]` + `withUnsafeMutableBytes` sin fugas de memoria manuales (`malloc`/`free`), implementando un *box blur* separable de 3 pasadas (aproximación O(W×H) de Gaussiano) como respaldo si la GPU no está disponible.

#### 5. `ImageIO` y `NSPasteboard`
En `Sources/SniprCore/Export/ImageExporter.swift`:
- `CGImageDestinationCreateWithData` codifica el mismo `CGImage` a PNG, JPEG, HEIC o TIFF cambiando únicamente el `UTType` (`format.utType.identifier as CFString`) y, para formatos con pérdida, pasando `kCGImageDestinationLossyCompressionQuality`.
- `copyToClipboard` construye un `NSPasteboardItem` con **dos representaciones simultáneas** (`.png` y `.tiff`) para compatibilidad universal entre navegadores web, Electron (Slack/Teams) y apps nativas de Apple.

---

## Módulo 5: Arquitectura híbrida `AppKit` + `SwiftUI` (`NSPanel`, `NSStatusItem`, `@Observable`, `Canvas`)

**Archivos clave:**
- `Sources/Snipr/App/SniprApp.swift`
- `Sources/Snipr/App/AppDelegate.swift`
- `Sources/Snipr/App/SniprState.swift`
- `Sources/Snipr/Overlay/CaptureOverlayController.swift`
- `Sources/Snipr/Overlay/OverlaySession.swift`
- `Sources/Snipr/Overlay/SelectionAndCanvasView.swift`
- `Sources/Snipr/Overlay/FloatingToolbarView.swift`
- `Sources/Snipr/Overlay/ToastHUDWindow.swift`

### Conceptos que verás en acción

En macOS profesional, la combinación ganadora es **AppKit para control de ventanas y sistema** + **SwiftUI para vistas declarativas, animaciones y estado reactivo**.

#### 1. Punto de entrada `@main` puro sin Xcode (`SniprApp.swift`)
```swift
@main
enum SniprMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
```
Fíjate en dos detalles clave:
- `.accessory` (junto con `LSUIElement = true` en `Info.plist`) hace que Snipr viva únicamente en la barra de menús sin aparecer en el Dock ni en `⌘Tab`.
- `let delegate = AppDelegate()` mantiene una referencia fuerte local durante toda la ejecución de `app.run()`, porque `NSApplication.delegate` es una propiedad `weak`.

#### 2. Ventanas especiales con `NSPanel` (`CaptureOverlayController.swift` y `ToastHUDWindow.swift`)
SwiftUI puro no permite configurar niveles de ventana por encima de la barra de menús ni ignorar las restricciones del *notch*. Por eso Snipr crea `OverlayPanel: NSPanel`:
- `level = .screenSaver` y `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]` permiten cubrir cualquier espacio, incluidas apps a pantalla completa.
- `override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }` impide que AppKit empuje la ventana debajo de la barra de menús.
- `NSHostingView(rootView: ...)` incrusta toda la UI de SwiftUI dentro del `NSPanel`.
- **`dismiss()` explícito (líneas 93–115):** remueve el monitor `NSEvent.removeMonitor(monitor)`, reemplaza `hosting.rootView = AnyView(EmptyView())`, desvincula `contentView = nil` y pone en `nil` `currentDisplay` y `session`. Así garantizas que un `CGImage` 5K (~50 MB descomprimidos) se libera al milisegundo de cerrar la captura.

#### 3. Estado moderno con `@Observable` (`SniprState.swift` y `OverlaySession.swift`)
En macOS 15+, el macro `@Observable` del framework `Observation` reemplaza al antiguo `ObservableObject` + `@Published`:
- SwiftUI rastrea automáticamente **qué propiedades específicas** lee cada subvista, evitando redibujos innecesarios.
- En `OverlaySession.swift` (líneas 45–47), los anclajes temporales de arrastre llevan **`@ObservationIgnored`** porque la UI nunca depende directamente de ellos.
- En `MenuBarView.swift` y `FloatingToolbarView.swift`, **`@Bindable`** genera enlaces bidireccionales (`$state.preferences.defaultFormat`, `$state.preferences.compressionQuality`) hacia un objeto `@Observable`.

#### 4. Gráficos interactivos en SwiftUI (`SelectionAndCanvasView.swift`)
- **`Canvas`**: dibuja trazos vectoriales en modo inmediato (`GraphicsContext`) a alta frecuencia de cuadros, mucho más rápido que crear cientos de `Path` como vistas individuales.
- **Recorte `evenOdd` (`dimmedBackdrop`, líneas 356–369):** agrega dos rectángulos al mismo `Path` (pantalla completa + `selectionRect`) y rellena con `FillStyle(eoFill: true)` para oscurecer solo el exterior y dejar la selección cristalina.
- **`onGeometryChange` (líneas 67–73):** mide el tamaño real de `FloatingToolbarView` cuando cambia entre herramientas (por ejemplo, al cambiar a `Ocultar`) para recolocar la barra sin salirse jamás de los bordes del monitor.

---

## Módulo 6: Pruebas modernas con Swift Testing (`@Suite`, `@Test`, `#expect`, `#require`)

**Archivos clave:**
- `Tests/SniprTests/AnnotationHistoryTests.swift`
- `Tests/SniprTests/AnnotationRendererTests.swift`
- `Tests/SniprTests/ImageExporterTests.swift`

### Conceptos que verás en acción

Swift 6 introduce **Swift Testing**, el sucesor moderno de `XCTest`, con sintaxis más expresiva basada en macros y ejecución paralela por defecto.

```swift
@Suite("AnnotationRenderer")
struct AnnotationRendererTests {
    @Test("Cropping produces exact 2x Retina pixel dimensions and preserves orientation")
    func cropProducesExactRetinaPixelDimensionsAndPreservesOrientation() throws {
        let base = try makeRetinaTestImage()
        let output = try renderer.render(...)
        #expect(output.width == 200)
        #expect(output.height == 160)
    }
}
```

#### Patrones de testing que aprenderás aquí:
1. **`@testable import SniprCore`**: permite acceder a símbolos `internal` del módulo bajo prueba si lo necesitas, manteniendo la encapsulación pública.
2. **`#expect` vs. `#require`**:
   - `#expect(condicion)` registra el fallo pero continúa evaluando las demás aserciones del test.
   - `try #require(opcional)` desenvuelve un opcional o exige una precondición y **detiene el test inmediatamente** si falla (ideal para inicializar `CGColorSpace`, `CGImage` o decodificar `CGImageSource`, evitando `force unwrap` `!`).
3. **Fixtures determinísticos en memoria (`makeRetinaTestImage`)**: en lugar de depender de archivos PNG externos en disco, `AnnotationRendererTests` sintetiza una imagen 400×400px (2x Retina para 200×200pt) con 4 cuadrantes de colores y un tablero de ajedrez. Luego inspecciona píxeles exactos `(x, y)` para demostrar matemáticamente que:
   - no existe inversión del eje Y,
   - las flechas no sobresalen de su punta,
   - el blur modifica píxeles **solo** dentro del rectángulo y deja idéntico byte a byte todo lo exterior.
4. **Validación de formatos binarios (`ImageExporterTests`)**: comprueba firmas reales (*magic bytes*: `89 50 4E 47` para PNG, `FF D8 FF` para JPEG, `ftyp` para HEIC, `II*\0` / `MM\0*` para TIFF) y decodifica de vuelta con `CGImageSource` (*round-trip*) para asegurar que cada formato es válido y conserva las dimensiones.

Ejecuta toda la suite en segundos con:
```bash
swift test --disable-xctest --enable-swift-testing
```

---

## Módulo 7: Retos prácticos propuestos (Tu hoja de ruta v1.1 / v2.0)

La mejor manera de consolidar Swift 6 es construir nuevas funcionalidades sobre tu propio código. Aquí tienes 5 retos ordenados por dificultad, con los archivos exactos que tocarás:

### Reto 1 (Principiante) · Abrir al iniciar sesión con `SMAppService`
**Objetivo:** agregar un toggle *"Abrir al iniciar sesión"* en `MenuBarView.swift` para que Snipr arranque solo cada vez que enciendas tu Mac.
- **Pistas:**
  - Importa `ServiceManagement` y usa `SMAppService.mainApp`.
  - Lee el estado actual con `SMAppService.mainApp.status == .enabled`.
  - Llama a `try SMAppService.mainApp.register()` o `try SMAppService.mainApp.unregister()` según el toggle, manejando el error con un mensaje limpio en `SniprState`.

### Reto 2 (Intermedio) · Herramienta de Texto (`T`) sobre la captura
- **Objetivo:** permitir hacer clic en el lienzo, escribir una etiqueta corta y aplanarla en el `CGImage` final.
- **Archivos a modificar:**
  1. `Annotation.swift`: agrega `case text` a `AnnotationTool` (atajo `"T"`, símbolo `"textformat"`) y `case text(origin: CGPoint, content: String, fontSize: CGFloat)` a `AnnotationKind`.
  2. `OverlaySession.swift` y `SelectionAndCanvasView.swift`: muestra un `TextField` flotante mientras se edita texto y desactiva temporalmente los atajos de una sola letra en `CaptureOverlayController.handleKeyDown` mientras el usuario escribe.
  3. `AnnotationRenderer.swift`: renderiza el texto con `NSAttributedString` / `CTLineDraw` (CoreText) respetando la inversión del eje Y y la escala Retina.
  4. `AnnotationRendererTests.swift`: prueba que los píxeles en la zona del texto cambian al color elegido.

### Reto 3 (Intermedio) · Atajo global personalizable
- **Objetivo:** permitir cambiar `⌘⇧2` desde `MenuBarView` y persistir la combinación en `CapturePreferences`.
- **Archivos a modificar:**
  1. `Annotation.swift`: agrega `hotkeyKeyCode: UInt32` y `hotkeyModifiers: UInt32` a `CapturePreferences`.
  2. `GlobalHotkeyManager.swift`: migra la clase a `@MainActor` (eliminando `@unchecked Sendable` y `NSLock`) y expón un estado si el registro falló por conflicto con otra app.
  3. `MenuBarView.swift` y `AppDelegate.swift`: captura una nueva combinación de teclas con `NSEvent.addLocalMonitorForEvents` y vuelve a llamar `hotkeyManager.registerHotkey(...)`.

### Reto 4 (Avanzado) · OCR instantáneo con el framework `Vision`
- **Objetivo:** añadir un botón/atajo (`⌘⇧O` o botón "Texto" en `FloatingToolbarView`) que reconozca texto dentro de `selectionRect` y lo copie al portapapeles como texto plano.
- **Pistas:**
  - Vincula `Vision` en `Package.swift` (`.linkedFramework("Vision")`).
  - Crea un servicio `TextRecognizing` en `SniprCore` usando `VNRecognizeTextRequest` (con `recognitionLevel = .accurate` y `recognitionLanguages = ["es", "en"]`) ejecutado sobre el `CGImage` recortado dentro de un método `async throws -> String`.
  - Muestra el resultado en `ToastHUDWindow` (`"Texto copiado al portapapeles"`).

### Reto 5 (Avanzado) · "Pin to Screen" (Fijar captura flotante) + Pruebas de `OverlaySession`
- **Objetivo:** pulsar un botón para desprender la captura aplanada en un `NSPanel` flotante movible y redimensionable (útil para tener una referencia visual mientras programas o diseñas), cerrable con doble clic o `Esc`.
- **Bonus de calidad:** mueve `OverlaySession` (o su lógica pura de geometría y selección) a `SniprCore` para cubrir con Swift Testing todos los casos borde de redimensionado con los 8 tiradores y límites de pantalla.

---

### Recursos oficiales recomendados para profundizar
- [The Swift Programming Language (Swift 6)](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/) — Capítulos *Concurrency*, *Enumerations* y *Protocols*.
- [Migrating to Swift 6](https://www.swift.org/migration/documentation/migrationguide/) — Guía oficial para entender `Sendable`, `@MainActor` y aislamiento de datos.
- [Swift Testing Documentation](https://developer.apple.com/documentation/testing) — Referencia completa de `@Suite`, `@Test`, `#expect`, `#require` y pruebas parametrizadas (`arguments:`).
- [ScreenCaptureKit Documentation](https://developer.apple.com/documentation/screencapturekit) — Captura moderna de alto rendimiento en macOS.
