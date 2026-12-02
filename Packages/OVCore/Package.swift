// swift-tools-version: 6.2
// OpenVision OC: pure logic shared by the app and its Linux tests (docs/fork/PLAN.md section 11).
// The only dependency is swift-crypto, pinned exactly. Its `Crypto` module is CryptoKit on
// Apple platforms and BoringSSL elsewhere, so this package builds and tests on Linux.

import PackageDescription

let package = Package(
    name: "OVCore",
    platforms: [
        .iOS("26.0"),
        .macOS(.v15),
    ],
    products: [
        .library(name: "OVCore", targets: ["OVCore"]),
    ],
    dependencies: [
        // 4.5.2, the newest 4.x, not 5.x: OVCore is linked into the app, whose swift-transformers
        // 1.4.0 and swift-huggingface 0.13.0 accept swift-crypto only below 5.0.0.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"),
    ],
    targets: [
        .target(
            name: "OVCore",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .testTarget(
            name: "OVCoreTests",
            dependencies: ["OVCore"]
        ),
    ]
)
