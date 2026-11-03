// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PDRCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "PDRCore", targets: ["PDRCore"]),
    ],
    targets: [
        .target(
            name: "PDRCore",
            resources: [.copy("Resources/OverpassMono-VariableFont_wght.ttf")]
        ),
        .testTarget(
            name: "PDRCoreTests",
            dependencies: ["PDRCore"]
        ),
    ]
)
