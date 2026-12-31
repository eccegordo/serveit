// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ServeIt",
    platforms: [.macOS(.v13)],
    targets: [
        // Everything that doesn't need the UI, so it can be tested.
        .target(name: "ServeItCore", path: "Sources/ServeItCore"),
        .executableTarget(name: "ServeIt", dependencies: ["ServeItCore"], path: "Sources/ServeIt"),
        .testTarget(name: "ServeItCoreTests", dependencies: ["ServeItCore"], path: "Tests/ServeItCoreTests"),
    ]
)
