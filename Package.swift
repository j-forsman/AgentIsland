// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AgentIsland",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AgentIsland", targets: ["AgentIslandApp"])
    ],
    targets: [
        .executableTarget(
            name: "AgentIslandApp",
            path: "Sources/AgentIslandApp"
        ),
        .testTarget(
            name: "AgentIslandTests",
            dependencies: ["AgentIslandApp"],
            path: "Tests/AgentIslandTests"
        )
    ]
)
