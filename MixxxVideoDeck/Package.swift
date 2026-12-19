// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MixxxVideoDeck",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MixxxVideoDeck", targets: ["MixxxVideoDeck"])
    ],
    targets: [
        .executableTarget(
            name: "MixxxVideoDeck",
            path: "Sources/MixxxVideoDeck",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreMIDI"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedLibrary("sqlite3")
            ]
        )
    ]
)
