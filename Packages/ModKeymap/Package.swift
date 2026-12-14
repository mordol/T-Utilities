// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ModKeymap",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ModKeymap", targets: ["ModKeymap"]),
    ],
    dependencies: [
        .package(path: "../TUCore"),
        .package(path: "../TUUI"),
    ],
    targets: [
        .target(name: "ModKeymap", dependencies: ["TUCore", "TUUI"]),
        .testTarget(name: "ModKeymapTests", dependencies: ["ModKeymap"]),
    ]
)
