// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GameMode",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GameMode", targets: ["GameModeApp"]),
    ],
    targets: [
        .target(name: "GameModeCore"),
        .executableTarget(name: "GameModeApp", dependencies: ["GameModeCore"]),
        // Executable, not .testTarget: swift-testing's macro plugin is unreliable on a CLT-only
        // toolchain (see Tests/CoreTests/main.swift).
        .executableTarget(name: "CoreTests", dependencies: ["GameModeCore"], path: "Tests/CoreTests"),
    ]
)
