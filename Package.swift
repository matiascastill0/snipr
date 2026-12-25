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
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "Snipr",
            dependencies: ["SniprCore"],
            path: "Sources/Snipr",
            linkerSettings: [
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
