// swift-tools-version: 5.10
import PackageDescription

var packageDependencies: [Package.Dependency] = []
var castCoreDependencies: [Target.Dependency] = []

#if canImport(Darwin)
packageDependencies.append(
    .package(url: "https://github.com/HaishinKit/HaishinKit.swift", from: "1.9.0")
)
castCoreDependencies.append(
    .product(name: "HaishinKit", package: "HaishinKit.swift")
)
#endif

let package = Package(
    name: "CastLite",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "CastCore", targets: ["CastCore"]),
        .library(name: "CastLiteBroadcastExtension", targets: ["CastLiteBroadcastExtension"]),
        .executable(name: "CastLiteServer", targets: ["CastLiteServer"]),
        .executable(name: "CastLiteHarness", targets: ["CastLiteHarness"])
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "CastCore",
            dependencies: castCoreDependencies,
            path: "Sources/CastCore"
        ),
        .target(
            name: "CastLiteBroadcastExtension",
            dependencies: ["CastCore"],
            path: "Sources/CastLiteBroadcastExtension",
            exclude: ["Info.plist"]
        ),
        .executableTarget(
            name: "CastLiteServer",
            dependencies: ["CastCore"],
            path: "Sources/CastLiteServer"
        ),
        .executableTarget(
            name: "CastLiteHarness",
            dependencies: ["CastCore"],
            path: "Sources/CastLiteHarness"
        ),
        .testTarget(
            name: "CastCoreTests",
            dependencies: ["CastCore", "CastLiteBroadcastExtension"],
            path: "Tests/CastCoreTests"
        )
    ]
)
