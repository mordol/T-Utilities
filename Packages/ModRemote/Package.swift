// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ModRemote",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ModRemote", targets: ["ModRemote"]),
    ],
    dependencies: [
        .package(path: "../TUCore"),
        .package(path: "../TUUI"),
        // Vendored TailRemote host, embedded as a library (Vendor/TailRemote/VENDORING.md).
        .package(path: "../../Vendor/TailRemote"),
    ],
    targets: [
        .target(
            name: "ModRemote",
            dependencies: ["TUCore", "TUUI", .product(name: "TailRemoteHost", package: "TailRemote")]
        ),
        .testTarget(
            name: "ModRemoteTests",
            dependencies: ["ModRemote", .product(name: "TailRemoteHost", package: "TailRemote")]
        ),
    ]
)
