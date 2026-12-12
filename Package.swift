// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "chargecap",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "chargecap", targets: ["chargecap"]),
        .executable(name: "chargecapd", targets: ["chargecapd"]),
        .executable(name: "ChargeCapBar", targets: ["ChargeCapBar"]),
    ],
    targets: [
        // Raw SMC access in C, so the kernel struct layout is exact.
        .target(
            name: "CSMC",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        // Shared logic: SMC wrapper, battery readings, config, policy, IPC.
        .target(
            name: "ChargeCapCore",
            dependencies: ["CSMC"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(name: "chargecap", dependencies: ["ChargeCapCore"]),
        .executableTarget(name: "chargecapd", dependencies: ["ChargeCapCore"]),
        .executableTarget(name: "ChargeCapBar", dependencies: ["ChargeCapCore"]),
        .testTarget(name: "ChargeCapCoreTests", dependencies: ["ChargeCapCore"]),
    ]
)
