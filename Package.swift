// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// Command Line Tools-only macOS environments lack a complete `Testing.framework`
/// (`_Testing_Foundation` modules are omitted), causing `swift test` to fail with
/// `no such module 'Testing'`. Fall back to the `swift-testing` SwiftPM package
/// automatically when no full Xcode `Testing.framework` is present (while full
/// Xcode environments such as CI continue using the bundled toolchain module).
let useSwiftTestingPackage: Bool = {
    if let override = ProcessInfo.processInfo.environment["ARCH_USE_SWIFT_TESTING_PACKAGE"] {
        return override == "1" || override.lowercased() == "true"
    }
    let fm = FileManager.default
    let suffix = "Platforms/MacOSX.platform/Developer/Library/Frameworks/Testing.framework"
    var developerDirs: [String] = []
    if let devDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !devDir.isEmpty {
        developerDirs.append(devDir)
    }
    if let selected = try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"), !selected.isEmpty {
        developerDirs.append(selected)
    }
    if let apps = try? fm.contentsOfDirectory(atPath: "/Applications") {
        for app in apps where app.hasPrefix("Xcode") && app.hasSuffix(".app") {
            developerDirs.append("/Applications/\(app)/Contents/Developer")
        }
    }
    return !developerDirs.contains { fm.fileExists(atPath: "\($0)/\(suffix)") }
}()

var packageDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/valpackett/SwiftCBOR.git", from: "0.7.1")
]
var testTargetDependencies: [Target.Dependency] = ["ArchCore"]

if useSwiftTestingPackage {
    packageDependencies.append(
        .package(url: "https://github.com/swiftlang/swift-testing.git", "6.0.0"..<"6.3.0")
    )
    testTargetDependencies.append(
        .product(name: "Testing", package: "swift-testing")
    )
}

let package = Package(
    name: "Arch",
    defaultLocalization: "ja",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "ArchCore", targets: ["ArchCore"]),
        .executable(name: "Arch", targets: ["Arch"])
    ],
    dependencies: packageDependencies,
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
                .linkedFramework("IOKit"),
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
            dependencies: testTargetDependencies,
            path: "Tests/ArchCoreTests"
        )
    ]
)
