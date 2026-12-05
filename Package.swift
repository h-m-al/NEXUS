// swift-tools-version: 6.2
import PackageDescription

// Logic-test harness only. The iOS app remains NEXUS.xcodeproj.
// SwiftUI views are intentionally excluded: Linux cannot build the iOS UI.
let package = Package(
    name: "NEXUSModerationCore",
    platforms: [.macOS(.v14), .iOS("26.0")],
    targets: [
        .target(
            name: "NEXUSModerationCore",
            path: "NEXUS/Features/Moderation/Core"
        ),
        .testTarget(
            name: "NEXUSModerationCoreTests",
            dependencies: ["NEXUSModerationCore"],
            path: "Tests/ModerationCoreTests"
        )
    ]
)
