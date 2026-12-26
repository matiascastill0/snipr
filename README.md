<p align="center">
  <img src="assets/snipr-mark.svg" alt="Snipr logo" width="96" height="96" />
</p>

<h1 align="center">Snipr</h1>

<p align="center">
  <strong>Capturas de pantalla y anotaciones instantáneas para macOS — nativo en Swift 6, minimalista y veloz como la luz.</strong>
</p>

<p align="center">
  <a href="https://github.com/matiascastill0/snipr/actions/workflows/ci.yml">
    <img src="https://github.com/matiascastill0/snipr/actions/workflows/ci.yml/badge.svg" alt="CI Status" />
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License" />
  </a>
  <img src="https://img.shields.io/badge/Swift-6.0-F05138.svg?logo=swift&logoColor=white" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/macOS-15.0%2B-141416.svg?logo=apple&logoColor=white" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/dependencies-0-34C759.svg" alt="Zero Dependencies" />
</p>

---

## Por qué existe Snipr

El flujo nativo de capturas en macOS (`⌘⇧4`) tiene dos fricciones diarias: esperar la miniatura flotante en la esquina para editar y descubrir que `⌘C` dentro de Marcación copia la imagen sin tus anotaciones.

**Snipr** resuelve eso con un flujo directo y minimalista:
1. Presionas **`⌘⇧2`** → congela la pantalla activa al instante (sin retraso).
2. Seleccionas el área y **anotas ahí mismo** (cuadro, flecha, lápiz, resaltador o blur/pixelado irreversible).
3. Presionas **`⌘C`** o **`Enter`** → aplana captura + trazos en resolución **Retina 2x (144 DPI)** en milisegundos, lo copia al portapapeles (PNG + TIFF) y desaparece liberando toda la memoria.

---

## Características clave

- **Sub-1 MB y modo reposo cero-recursos:** binario de **~644 KB** (bundle completo `Snipr.app` de **~816 KB** con `-Osize`, `-dead_strip`, `strip` e ícono `.icns` zlib-9), **0 dependencias externas**, **0.0% CPU en reposo**, `ToastHUDWindow` en AppKit puro, `NSPopover`/overlay destruidos al cerrarse y liberación inmediata del `CIContext` de Metal tras exportar.
- **Algoritmos nativos de alto rendimiento:** simplificación **Ramer–Douglas–Peucker** iterativa para trazos a 120 Hz, renderizado **Curvo en un solo pase**, blur/pixelado por **ROI** con fallback **SIMD `vImage` (`Accelerate`)** y **portapapeles perezoso** (`NSPasteboardItemDataProvider` para TIFF bajo demanda).
- **Siempre listo (`SMAppService`):** se instala en `/Applications/Snipr.app`, se registra en *Ítems de inicio* nativos de macOS (sin LaunchAgents ocultos) y cuenta con guardia de instancia única para que nunca tengas que volver a abrirlo manualmente.
- **Privacidad verificable (Zero-Network):** sin telemetría, sin conexión a internet y sin permiso de *Accesibilidad* (atajos globales vía `Carbon.HIToolbox`).
- **Anotación in-place estilo Apple:** barra flotante traslúcida (`.ultraThinMaterial`) con posicionamiento inteligente, 8 handles de redimensionado y píldora de dimensiones en vivo.
- **Censura segura y fail-closed (`B`):** elige entre **Sólido** (bloqueo opaco irreversible recomendado para contraseñas y API keys), **Pixelado** o **Desenfoque**, todos aplanados al píxel y con fallo seguro si no se pueden aplicar.
- **Modo Presentación y bordes curvos (`M`):** recorta automáticamente tus capturas con **esquinas redondeadas estilo macOS (`12pt`)** sobre fondo transparente (PNG/TIFF/HEIC) o con marcos arquitectónicos (**Grafito, Claro, Océano**) + sombra suave; configurable por defecto en la barra de menú.
- **OCR 100% offline (`O`):** extrae texto de cualquier captura con `Vision.framework` en memoria (sin archivos temporales ni red) respetando siempre tus zonas censuradas.
- **Pasos numerados (`N`) y Texto flotante (`T`):** ideales para tutoriales y documentación, aplanados con `CoreText` y protegidos contra caracteres Bidi/Zalgo.
- **Guardado rápido seguro (`⇧⌘S`):** recuerda tu última carpeta y escribe de forma exclusiva (`O_CREAT | O_EXCL | O_NOFOLLOW`, permisos `0600`) inmune a sobrescrituras y ataques de symlinks.
- **Exportación multi-formato (`⌘S`):** **PNG**, **JPEG**, **HEIC** y **TIFF** nativos vía `ImageIO` con metadatos Retina DPI (pega a tamaño físico 1:1 en Notas, Mail, Slack, Teams y Notion).
- **Compila sin Xcode completo:** proyecto limpio de **Swift Package Manager** (`swift build` / `swift test` + `scripts/bundle.sh`).

---

## Atajos de teclado

| Atajo | Acción |
| :--- | :--- |
| **`⌘ ⇧ 2`** | Iniciar captura instantánea desde cualquier app |
| **`R`** | Rectángulo / Cuadro |
| **`A`** | Flecha geométrica |
| **`P`** | Lápiz / trazo libre suavizado |
| **`H`** | Resaltador semitransparente |
| **`N`** | Pasos numerados automáticos (`① ② ③`) |
| **`T`** | Texto flotante inline (`↵` confirmar · `Esc` cancelar) |
| **`B`** | Censura: **Sólido** (irreversible), Pixelado o Desenfoque |
| **`M`** | Alternar estilo de borde / presentación (**Curvo · Grafito · Claro · Océano · Clásico**) |
| **`V`** | Mover / ajustar el área seleccionada |
| **`O`** | Extraer texto con OCR offline (`Vision`) al portapapeles |
| **`⌘ Z` / `⇧ ⌘ Z`** | Deshacer / Rehacer anotación |
| **`⌘ C` o `Enter`** | Aplanar captura + anotaciones, copiar al portapapeles y cerrar |
| **`⌘ S`** | Guardar archivo eligiendo carpeta y formato (PNG, JPEG, HEIC o TIFF) |
| **`⇧ ⌘ S`** | Guardado rápido exclusivo (`0600`) en la última carpeta usada |
| **`Esc`** | Cancelar y liberar memoria inmediatamente |

---

## Arquitectura

Snipr separa toda la lógica pura y testeable en **`SniprCore`** (librería SwiftPM) y mantiene la interfaz minimalista en **`Snipr`** (ejecutable macOS):

```mermaid
flowchart TD
    HK["GlobalHotkeyManager<br/>(Carbon ⌘⇧2 · @MainActor)"] --> APP["AppDelegate"]
    MB["MenuBarView<br/>(NSStatusItem + Popover)"] --> APP
    APP --> CAP["ScreenCaptureKitService<br/>(SCScreenshotManager)"]
    CAP -->|"CapturedDisplay (Retina CGImage)"| OV["CaptureOverlayController<br/>(NSPanel .screenSaver)"]
    OV --> VIEW["SelectionAndCanvasView<br/>(Canvas 120fps + FloatingToolbar)"]
    VIEW --> HIST["AnnotationHistory<br/>(Undo/Redo inmutable)"]
    VIEW -->|"⌘C / Enter / ⌘S"| REND["AnnotationRenderer<br/>(CoreGraphics + CoreImage)"]
    REND -->|"CGImage aplanado 2x"| EXP["ImageExporter<br/>(PNG / JPEG / HEIC / TIFF + 144 DPI)"]
    EXP --> TOAST["ToastHUDWindow"]
```

### Estructura del repositorio

```text
Snipr/
├── Package.swift                      # Swift 6.0 · SniprCore + Snipr + SniprTests
├── Sources/
│   ├── SniprCore/
│   │   ├── Models/                    # Value types Sendable, Undo/Redo y protocolos
│   │   ├── Capture/                   # ScreenCaptureKit (Retina, excluye Snipr)
│   │   ├── Hotkeys/                   # Carbon HIToolbox global hotkey (@MainActor)
│   │   ├── Rendering/                 # Aplanado CoreGraphics + blur CoreImage
│   │   └── Export/                    # ImageIO multi-formato + 144 DPI + Pasteboard
│   └── Snipr/
│       ├── App/                       # Entry point SwiftPM, AppDelegate y estado @Observable
│       ├── Overlay/                   # NSPanel fullscreen, Canvas, Toolbar flotante y Toast
│       └── MenuBar/                   # Popover minimalista de preferencias
├── Tests/SniprTests/                  # 20 pruebas unitarias en Swift Testing
├── scripts/bundle.sh                  # Compilación release, AppIcon.icns y firma local
├── assets/                            # Logo geométrico SVG
└── docs/SWIFT_LEARNING_GUIDE.md       # Guía práctica de Swift 6 basada en este código
```

---

## Instalación y compilación local (sin Xcode)

Solo necesitas **macOS 15.0+** y **Command Line Tools** (`xcode-select --install`):

```bash
git clone https://github.com/matiascastill0/snipr.git
cd snipr

# Compilar, instalar en /Applications/Snipr.app y activar inicio automático
./scripts/install.sh
```

Si prefieres solo empaquetarlo localmente sin instalarlo en `/Applications`:
```bash
./scripts/bundle.sh && open dist/Snipr.app
```

La primera vez que presiones `⌘⇧2`, macOS pedirá activar **Snipr** en *Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla y audio del sistema*.

> **Nota sobre firmas en macOS:** Las compilaciones locales (`./scripts/bundle.sh`) y de CI usan firma *ad-hoc* con **Hardened Runtime** (sin notarización de Apple Developer ID). Si descargas el `.zip` desde GitHub Actions en lugar de compilarlo localmente, macOS Gatekeeper mostrará el aviso habitual de app de código abierto no notarizada; compilar localmente con `./scripts/bundle.sh` es la vía más limpia y verificable.

### Ejecutar las pruebas unitarias (Swift Testing)

```bash
swift test --disable-xctest --enable-swift-testing
```

---

## Seguridad y privacidad

Consulta [SECURITY.md](SECURITY.md) para ver el detalle completo de la arquitectura **Zero-Network**, permisos mínimos y política de reporte de vulnerabilidades.

## Roadmap

- **v1.0:** Captura instantánea Retina, anotaciones (`R/A/P/H/B/V`), Undo/Redo, copia 144 DPI y exportación PNG/JPEG/HEIC/TIFF.
- **v1.1 (Actual):** Modo reposo cero-recursos + `SMAppService` Launch at Login, Pasos numerados (`N`), Texto flotante (`T`), OCR offline (`O`) respetando redacciones, y Guardado rápido seguro (`⇧⌘S`).
- **v1.2:** Captura de ventana con `Espacio`, pin flotante (`⌘P`), lupa/color picker (`C`) y grabación ligera de región en MP4/GIF (`ScreenCaptureKit` + `AVAssetWriter`).

## Aprende Swift 6 con este proyecto

Si estás aprendiendo Swift moderno, revisa [docs/SWIFT_LEARNING_GUIDE.md](docs/SWIFT_LEARNING_GUIDE.md): recorre módulo por módulo los conceptos de Swift 6 (`Sendable`, `@MainActor`, `@Observable`, `CoreGraphics`, `ScreenCaptureKit`, `Carbon` y **Swift Testing**) usando el código real de Snipr.

## Licencia

Distribuido bajo la licencia [MIT](LICENSE).
