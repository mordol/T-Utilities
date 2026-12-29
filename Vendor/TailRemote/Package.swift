// swift-tools-version: 6.2
import PackageDescription

// T-Utilities' own manifest (upstream builds an app with macos/Package.swift). See VENDORING.md.

/// Used by both C targets: Mbed TLS must be compiled with the same configuration its headers are read with.
let mbedTLSSettings: [CSetting] = [
    .define("MBEDTLS_CONFIG_FILE", to: "\"mbedtls_tailrtc_config.h\""),
    .define("TAILRTC_DTLS_SERVER_ONLY", to: "1"),
]

let documents = ["LICENSE", "README.md", "THIRD_PARTY_LICENSES.md", "VENDORING.md"]

let package = Package(
    name: "TailRemote",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TailRemoteHost", targets: ["TailRemoteHost"]),
    ],
    targets: [
        .target(
            name: "CMbedTLS",
            path: ".",
            exclude: ["macos", "shared", "web", "Embedding", "tailrtc/src"] + documents,
            sources: ["mbedtls/library"],
            publicHeadersPath: "mbedtls/include",
            cSettings: mbedTLSSettings + [
                .headerSearchPath("mbedtls/library"),
                .headerSearchPath("tailrtc/third_party"),
                .headerSearchPath("tailrtc/third_party/apple_alt"),
            ]
        ),
        .target(
            name: "CTailRTC",
            dependencies: ["CMbedTLS"],
            path: "macos/Sources/CTailRTC",
            cSettings: mbedTLSSettings + [
                .headerSearchPath("../../../tailrtc/include"),
                .headerSearchPath("../../../tailrtc/src"),
                .headerSearchPath("../../../tailrtc/third_party"),
                .headerSearchPath("../../../tailrtc/third_party/apple_alt"),
            ],
            linkerSettings: [.linkedFramework("Security"), .linkedFramework("CoreFoundation")]
        ),
        .target(
            name: "VirtualDisplay",
            path: "macos/Sources/VirtualDisplay",
            linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]
        ),
        .target(
            name: "TailRemoteHost",
            dependencies: ["CTailRTC", "VirtualDisplay"],
            path: ".",
            exclude: ["macos/Sources/CTailRTC", "macos/Sources/VirtualDisplay", "mbedtls", "shared", "tailrtc"] + documents,
            sources: ["macos/Sources/TailRemote", "Embedding"],
            resources: [.copy("web")],
            swiftSettings: [.define("TAILREMOTE_RELEASE_APP"), .swiftLanguageMode(.v5)]
        ),
    ]
)
