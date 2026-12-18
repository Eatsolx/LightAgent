// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LightAgent",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "LightAgent", targets: ["LightAgent"])],
    targets: [
        .target(name: "LightCore"),
        .executableTarget(
            name: "LightAgent", dependencies: ["LightCore"],
            resources: [
                .copy("Resources/Web"),
                .copy("Resources/LightAgent.icon"),
            ]),
        .testTarget(name: "LightCoreTests", dependencies: ["LightCore"]),
        .testTarget(name: "LightAgentTests", dependencies: ["LightAgent", "LightCore"]),
    ]
)
