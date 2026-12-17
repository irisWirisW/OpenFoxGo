// swift-tools-version: 6.2

import PackageDescription

// Set `YEHUGOKIT_LOCAL=1` when developing against `Private/YehuGoKit` source code locally.
// By default, the app links against the precompiled Apple Silicon `Frameworks/YehuGoKit-arm64.xcframework`.
// Developers building for Intel (`x86_64`) can either set `YEHUGOKIT_ARCH=x86_64` or change
// `defaultFrameworkArch` below to `"x86_64"` to use `Frameworks/YehuGoKit-x86_64.xcframework`.
let useLocalYehuGoKit = Context.environment["YEHUGOKIT_LOCAL"] == "1"
let defaultFrameworkArch = "arm64"
let selectedFrameworkArch: String = {
    switch Context.environment["YEHUGOKIT_ARCH"] {
    case "x86", "x86_64":
        return "x86_64"
    case "arm64":
        return "arm64"
    default:
        return defaultFrameworkArch
    }
}()

let yehuGoKitDependency: Target.Dependency = useLocalYehuGoKit
    ? .product(name: "YehuGoKit", package: "YehuGoKit")
    : "YehuGoKit"

var packageDependencies: [Package.Dependency] = []
if useLocalYehuGoKit {
    packageDependencies.append(.package(name: "YehuGoKit", path: "Private/YehuGoKit"))
}

var packageTargets: [Target] = [
    .target(
        name: "OpenFoxGoDesktop",
        dependencies: [yehuGoKitDependency],
        path: "Sources/OpenFoxGo",
        resources: [
            .process("Resources"),
        ]
    ),
    .executableTarget(
        name: "OpenFoxGo",
        dependencies: ["OpenFoxGoDesktop"],
        path: "Sources/OpenFoxGoLauncher"
    ),
    .testTarget(
        name: "OpenFoxGoTests",
        dependencies: ["OpenFoxGoDesktop", yehuGoKitDependency],
        path: "Tests/OpenFoxGoTests"
    ),
]

if !useLocalYehuGoKit {
    packageTargets.insert(
        .binaryTarget(
            name: "YehuGoKit",
            path: "Frameworks/YehuGoKit-\(selectedFrameworkArch).xcframework"
        ),
        at: 0
    )
}

let package = Package(
    name: "OpenFoxGo",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .executable(
            name: "OpenFoxGo",
            targets: ["OpenFoxGo"]
        ),
    ],
    dependencies: packageDependencies,
    targets: packageTargets
)
