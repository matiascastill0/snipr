#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Snipr"
BUNDLE_ID="com.matiascastill0.snipr"
VERSION="1.2.0"
BUILD_NUMBER="3"
UNIVERSAL=0

for arg in "$@"; do
    case "${arg}" in
        --universal) UNIVERSAL=1 ;;
        *)
            echo "Unknown argument: ${arg}" >&2
            echo "Usage: $0 [--universal]" >&2
            exit 1
            ;;
    esac
done

DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT INT TERM

cd "${ROOT_DIR}"
if [[ "${UNIVERSAL}" -eq 1 ]]; then
    echo "==> Building ${APP_NAME} (universal arm64 + x86_64 release + Osize + dead_strip)..."
    swift build -c release --triple arm64-apple-macosx -Xswiftc -Osize -Xlinker -dead_strip
    swift build -c release --triple x86_64-apple-macosx -Xswiftc -Osize -Xlinker -dead_strip
    ARM64_BIN="${ROOT_DIR}/.build/arm64-apple-macosx/release/${APP_NAME}"
    X86_BIN="${ROOT_DIR}/.build/x86_64-apple-macosx/release/${APP_NAME}"
    if [[ ! -f "${ARM64_BIN}" || ! -f "${X86_BIN}" ]]; then
        echo "Error: Universal slice binary missing (${ARM64_BIN} / ${X86_BIN})" >&2
        exit 1
    fi
    BINARY_PATH="${TMP_DIR}/${APP_NAME}-universal"
    lipo -create -output "${BINARY_PATH}" "${ARM64_BIN}" "${X86_BIN}"
else
    echo "==> Building ${APP_NAME} (native release + Osize + dead_strip)..."
    swift build -c release -Xswiftc -Osize -Xlinker -dead_strip
    BINARY_PATH="${ROOT_DIR}/.build/release/${APP_NAME}"
fi

if [[ ! -f "${BINARY_PATH}" ]]; then
    echo "Error: Release binary not found at ${BINARY_PATH}" >&2
    exit 1
fi

echo "==> Creating ${APP_NAME}.app bundle structure..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BINARY_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
strip -u -r "${MACOS_DIR}/${APP_NAME}"
printf "APPL????" > "${CONTENTS_DIR}/PkgInfo"

echo "==> Writing Contents/Info.plist..."
cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>es</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Snipr necesita permiso de Grabación de Pantalla para capturar y anotar tu pantalla al instante.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

plutil -lint "${CONTENTS_DIR}/Info.plist" >/dev/null

echo "==> Generating minimalist Snipr AppIcon.icns..."
ICON_GEN_SWIFT="${TMP_DIR}/GenerateSniprIcon.swift"
ICONSET_DIR="${TMP_DIR}/AppIcon.iconset"
mkdir -p "${ICONSET_DIR}"

cat > "${ICON_GEN_SWIFT}" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func drawSniprIcon(pixelSize: Int) -> CGImage? {
    let s = CGFloat(pixelSize)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: pixelSize,
              height: pixelSize,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Flip to top-left coordinate system matching our 256x256 geometric grid
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: s / 256.0, y: -(s / 256.0))

    // 1. Matte obsidian macOS squircle
    let squircleRect = CGRect(x: 16, y: 16, width: 224, height: 224)
    let squirclePath = CGPath(roundedRect: squircleRect, cornerWidth: 52, cornerHeight: 52, transform: nil)

    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let bgColors = [
        CGColor(srgbRed: 0.110, green: 0.110, blue: 0.122, alpha: 1.0), // #1C1C1F
        CGColor(srgbRed: 0.063, green: 0.063, blue: 0.071, alpha: 1.0)  // #101012
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 128, y: 16),
            end: CGPoint(x: 128, y: 240),
            options: []
        )
    }
    ctx.restoreGState()

    // Hairline architectural inner rim
    let rimRect = CGRect(x: 17, y: 17, width: 222, height: 222)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: 51, cornerHeight: 51, transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10))
    ctx.setLineWidth(2.0)
    ctx.strokePath()

    // 2. Subtle inner crop guide frame
    let guideRect = CGRect(x: 68, y: 68, width: 120, height: 120)
    let guidePath = CGPath(roundedRect: guideRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
    ctx.addPath(guidePath)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(3.0)
    ctx.strokePath()

    // 3. Precision center reticle
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.34))
    ctx.setLineWidth(3.0)
    ctx.setLineCap(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 128, y: 117))
    ctx.addLine(to: CGPoint(x: 128, y: 139))
    ctx.move(to: CGPoint(x: 117, y: 128))
    ctx.addLine(to: CGPoint(x: 139, y: 128))
    ctx.strokePath()

    // 4. Bold architectural crop brackets (top-left & bottom-right)
    ctx.setStrokeColor(CGColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1.0)) // #F5F5F7
    ctx.setLineWidth(14.0)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let topLeft = CGMutablePath()
    topLeft.move(to: CGPoint(x: 68, y: 124))
    topLeft.addLine(to: CGPoint(x: 68, y: 76))
    topLeft.addQuadCurve(to: CGPoint(x: 76, y: 68), control: CGPoint(x: 68, y: 68))
    topLeft.addLine(to: CGPoint(x: 124, y: 68))
    ctx.addPath(topLeft)
    ctx.strokePath()

    let bottomRight = CGMutablePath()
    bottomRight.move(to: CGPoint(x: 188, y: 132))
    bottomRight.addLine(to: CGPoint(x: 188, y: 180))
    bottomRight.addQuadCurve(to: CGPoint(x: 180, y: 188), control: CGPoint(x: 188, y: 188))
    bottomRight.addLine(to: CGPoint(x: 132, y: 188))
    ctx.addPath(bottomRight)
    ctx.strokePath()

    // 5. Single matte Swiss vermilion shutter dot (top-right focal point)
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.231, blue: 0.188, alpha: 1.0)) // #FF3B30
    ctx.fillEllipse(in: CGRect(x: 184 - 14, y: 72 - 14, width: 28, height: 28))

    return ctx.makeImage()
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "GenerateSniprIcon", code: 1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "GenerateSniprIcon", code: 2)
    }
}

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: GenerateSniprIcon <iconset_dir> [preview_png_path]\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in sizes {
    guard let image = drawSniprIcon(pixelSize: px) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    try savePNG(image, to: iconsetURL.appendingPathComponent(filename))
}

if CommandLine.arguments.count >= 3, let preview = drawSniprIcon(pixelSize: 1024) {
    try savePNG(preview, to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
SWIFT

ICON_GEN_BIN="${TMP_DIR}/GenerateSniprIcon"
swiftc -O "${ICON_GEN_SWIFT}" -o "${ICON_GEN_BIN}"
if [[ "${SNIPR_EXPORT_ICON_PREVIEW:-0}" == "1" ]]; then
    "${ICON_GEN_BIN}" "${ICONSET_DIR}" "${DIST_DIR}/Snipr-icon-preview.png"
else
    "${ICON_GEN_BIN}" "${ICONSET_DIR}"
fi

# Pack lossless zlib-9 PNG chunks directly into a standard macOS .icns container
# (cuts geometric icon size by ~70% vs default iconutil while keeping full 1024px Retina fidelity).
python3 - "${ICONSET_DIR}" "${RESOURCES_DIR}/AppIcon.icns" <<'PY'
import pathlib, struct, sys, zlib

iconset = pathlib.Path(sys.argv[1])
out_icns = pathlib.Path(sys.argv[2])

def recompress_png_lossless(data: bytes) -> bytes:
    """Recompresses IDAT with zlib level 9 and strips ancillary metadata chunks (100% lossless)."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        return data
    pos = 8
    ihdr = None
    idat_parts = []
    while pos + 8 <= len(data):
        length, ctype = struct.unpack(">I4s", data[pos:pos+8])
        chunk_data = data[pos+8:pos+8+length]
        pos += 12 + length
        if ctype == b"IHDR":
            ihdr = chunk_data
        elif ctype == b"IDAT":
            idat_parts.append(chunk_data)
        elif ctype == b"IEND":
            break
    if not ihdr or not idat_parts:
        return data

    raw = zlib.decompress(b"".join(idat_parts))
    best_z = zlib.compress(raw, 9)
    def make_chunk(ctype: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(ctype + payload) & 0xFFFFFFFF
        return struct.pack(">I4s", len(payload), ctype) + payload + struct.pack(">I", crc)

    rebuilt = b"\x89PNG\r\n\x1a\n" + make_chunk(b"IHDR", ihdr) + make_chunk(b"IDAT", best_z) + make_chunk(b"IEND", b"")
    return rebuilt if len(rebuilt) < len(data) else data

# Standard modern macOS PNG-backed ICNS icon types (16px..1024px Retina)
mapping = [
    (b"icp4", "icon_16x16.png"),
    (b"ic11", "icon_16x16@2x.png"),
    (b"icp5", "icon_32x32.png"),
    (b"ic12", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"),
    (b"ic13", "icon_128x128@2x.png"),
    (b"ic08", "icon_256x256.png"),
    (b"ic14", "icon_256x256@2x.png"),
    (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"),
]

chunks = bytearray()
for ostype, filename in mapping:
    png_bytes = recompress_png_lossless((iconset / filename).read_bytes())
    chunks += struct.pack(">4sI", ostype, 8 + len(png_bytes)) + png_bytes

out_icns.write_bytes(struct.pack(">4sI", b"icns", 8 + len(chunks)) + chunks)
PY

SIGN_IDENTITY="${SNIPR_SIGN_IDENTITY:--}"
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "==> Ad-hoc codesigning ${APP_NAME}.app (Hardened Runtime)..."
    codesign --force --options runtime --sign - "${APP_BUNDLE}"
    SIGN_LABEL="Ad-hoc (verified)"
elif [[ "${SIGN_IDENTITY}" == "Developer ID Application:"* ]]; then
    echo "==> Codesigning ${APP_NAME}.app with Developer ID '${SIGN_IDENTITY}' (Hardened Runtime + Timestamp)..."
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
    SIGN_LABEL="${SIGN_IDENTITY} (verified)"
else
    echo "==> Codesigning ${APP_NAME}.app with local identity '${SIGN_IDENTITY}' (Hardened Runtime)..."
    codesign --force --options runtime --timestamp=none --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
    SIGN_LABEL="${SIGN_IDENTITY} (verified)"
fi

echo "==> Verifying signature..."
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

BINARY_SIZE="$(du -sh "${MACOS_DIR}/${APP_NAME}" | awk '{print $1}')"
BUNDLE_SIZE="$(du -sh "${APP_BUNDLE}" | awk '{print $1}')"
ARCH_INFO="$(lipo -archs "${MACOS_DIR}/${APP_NAME}")"

echo ""
echo "=========================================="
echo "  ${APP_NAME}.app bundled successfully"
echo "=========================================="
echo "  Version     : ${VERSION} (${BUILD_NUMBER})"
echo "  Archs       : ${ARCH_INFO}"
echo "  Bundle Path : ${APP_BUNDLE}"
echo "  Binary Size : ${BINARY_SIZE}"
echo "  Bundle Size : ${BUNDLE_SIZE}"
echo "  Signed      : ${SIGN_LABEL}"
echo "=========================================="
