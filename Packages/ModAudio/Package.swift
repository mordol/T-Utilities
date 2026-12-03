// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ModAudio",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ModAudio", targets: ["ModAudio"]),
    ],
    dependencies: [
        .package(path: "../TUCore"),
        .package(path: "../TUUI"),
    ],
    targets: [
        .target(name: "ModAudio", dependencies: ["TUCore", "TUUI"]),
        .testTarget(name: "ModAudioTests", dependencies: ["ModAudio"]),
    ]
)
