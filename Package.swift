// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DigitalPaperController",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "DigitalPaperController",
            targets: ["DigitalPaperController"]
        )
    ],
    targets: [
        .executableTarget(
            name: "DigitalPaperController",
            path: "Sources/DigitalPaperController",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Security"),
                .linkedFramework("IOKit")
            ]
        )
    ]
)
