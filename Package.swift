// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Arch",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "ArchCore", targets: ["ArchCore"]),
        .executable(name: "Arch", targets: ["Arch"])
    ],
    dependencies: [
        .package(url: "https://github.com/valpackett/SwiftCBOR.git", from: "0.7.1")
    ],
    targets: [
        .target(
            name: "ArchObjCBridge",
            path: "Sources/ArchObjCBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "ArchCore",
            dependencies: [
                "ArchObjCBridge",
                .product(name: "SwiftCBOR", package: "SwiftCBOR")
            ],
            path: "Sources/ArchCore",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("Translation"),
                .linkedFramework("WebKit")
            ]
        ),
        .executableTarget(
            name: "Arch",
            dependencies: ["ArchCore"],
            path: "Sources/Arch"
        ),
        .testTarget(
            name: "ArchCoreTests",
            dependencies: ["ArchCore"],
            path: "Tests/ArchCoreTests"
        )
    ]
)
