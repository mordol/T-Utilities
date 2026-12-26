// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ModMouse",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ModMouse", targets: ["ModMouse"]),
    ],
    dependencies: [
        .package(path: "../TUCore"),
        .package(path: "../TUUI"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0"),
    ],
    targets: [
        .target(name: "ModMouse", dependencies: ["TUCore", "TUUI", "KeyboardShortcuts"]),
        .testTarget(name: "ModMouseTests", dependencies: ["ModMouse"]),
    ]
)
