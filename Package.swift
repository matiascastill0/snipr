// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Snipr",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "SniprCore",
            targets: ["SniprCore"]
        ),
        .executable(
            name: "Snipr",
            targets: ["Snipr"]
        )
    ],
    targets: [
        .target(
            name: "SniprCore",
            path: "Sources/SniprCore",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreText"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Vision")
            ]
        ),
        .executableTarget(
            name: "Snipr",
            dependencies: ["SniprCore"],
            path: "Sources/Snipr",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "SniprTests",
            dependencies: ["SniprCore"],
            path: "Tests/SniprTests"
        )
    ]
)
