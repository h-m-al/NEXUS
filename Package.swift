// swift-tools-version: 6.2
import PackageDescription

// Xcode builds the synchronized NEXUS folder as one app. SwiftPM checks the same core files by feature.
let package = Package(
    name: "NEXUSSprint2",
    platforms: [.macOS(.v14), .iOS("26.0")],
    targets: [
        .target(name: "NexusPlatformCore", path: "NEXUS/Platform/Core"),
        .target(name: "NEXUSModerationCore", dependencies: ["NexusPlatformCore"], path: "NEXUS/Features/Moderation/Core"),
        .target(name: "NexusCommunityCore", dependencies: ["NexusPlatformCore"], path: "NEXUS/Features/Community/Core"),
        .target(name: "NexusDiscoveryCore", dependencies: ["NexusPlatformCore"], path: "NEXUS/Features/Discovery/Core"),
        .target(name: "NexusCoachingCore", dependencies: ["NexusPlatformCore"], path: "NEXUS/Features/Coaching/Core"),
        .target(name: "EmulatorTestSupport", path: "Tests/Support"),
        .testTarget(name: "PlatformCoreTests", dependencies: ["NexusPlatformCore"], path: "Tests/PlatformCoreTests"),
        .testTarget(name: "NEXUSModerationCoreTests", dependencies: ["NEXUSModerationCore", "NexusPlatformCore"], path: "Tests/ModerationCoreTests"),
        .testTarget(name: "CommunityCoreTests", dependencies: ["NexusCommunityCore", "NexusPlatformCore"], path: "Tests/CommunityCoreTests"),
        .testTarget(name: "DiscoveryCoreTests", dependencies: ["EmulatorTestSupport", "NexusDiscoveryCore", "NexusPlatformCore"], path: "Tests/DiscoveryCoreTests"),
        .testTarget(name: "CoachingCoreTests", dependencies: ["NexusCoachingCore", "NexusPlatformCore"], path: "Tests/CoachingCoreTests"),
        .testTarget(name: "JourneyTests", dependencies: ["EmulatorTestSupport", "NexusCommunityCore", "NexusDiscoveryCore", "NEXUSModerationCore", "NexusCoachingCore", "NexusPlatformCore"], path: "Tests/JourneyTests")
    ]
)
