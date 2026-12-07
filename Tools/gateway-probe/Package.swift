// swift-tools-version: 6.2
// OpenVision OC: gateway-probe drives OVCore's GatewayClient against a real, throwaway OpenClaw
// gateway in the contract test (docs/fork/PLAN.md section 12, layer 3). It runs on Linux and is not
// part of the app. swift-nio supplies its WebSocket, because URLSessionWebSocketTask can't connect
// on Linux (docs/fork/DECISIONS.md 41); OVCore itself gains no dependency. Its tests run in
// contract/run.sh. Pinned exactly, with Package.resolved committed.

import PackageDescription

let package = Package(
    name: "gateway-probe",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "gateway-probe", targets: ["GatewayProbe"]),
    ],
    dependencies: [
        .package(path: "../../Packages/OVCore"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.105.3"),
        // For the tests' WebSocket handshake (Insecure.SHA1); the version OVCore pins.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"),
    ],
    targets: [
        .executableTarget(
            name: "GatewayProbe",
            dependencies: [
                .product(name: "OVCore", package: "OVCore"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "GatewayProbeTests",
            dependencies: [
                "GatewayProbe",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]
        ),
    ]
)
