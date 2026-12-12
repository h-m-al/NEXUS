// swift-tools-version: 6.2
import PackageDescription

// Portable logic tests. The synchronized Xcode target includes the SwiftUI screens as well.
let package = Package(
    name: "NEXUSModerationCore",
    platforms: [.macOS(.v14), .iOS("26.0")],
    targets: [
        .target(name: "NEXUSModerationCore", path: "NEXUS/Features/Moderation/Core"),
        .target(name: "NexusCommunityCore", path: "NEXUS/Features/Community/Core"),
        .target(name: "NexusDiscoveryCore", path: "NEXUS/Features/Discovery/Core"),
        .testTarget(
            name: "NEXUSModerationCoreTests",
            dependencies: ["NEXUSModerationCore"],
            path: "Tests/ModerationCoreTests"
        ),
        .testTarget(
            name: "CommunityCoreTests",
            dependencies: ["NexusCommunityCore"],
            path: "Tests/CommunityCoreTests"
        ),
        .testTarget(
            name: "DiscoveryCoreTests",
            dependencies: ["NexusDiscoveryCore"],
            path: "Tests/DiscoveryCoreTests"
        ),
        .testTarget(
            name: "JourneyTests",
            dependencies: ["NexusCommunityCore", "NexusDiscoveryCore"],
            path: "Tests/JourneyTests"
        )
    ]
)
