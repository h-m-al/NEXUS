import Foundation
import Testing
@testable import NexusDiscoveryCore

@Suite("Team clip delivery")
struct HighlightDeliveryTests {
    @Test func publishedClipUsesOnlyThePublicVideoCDN() {
        #expect(HighlightDelivery.cloudURL(assetID: "val-retake", cloud: "team-demo")?.absoluteString
                == "https://res.cloudinary.com/team-demo/video/upload/nexus/sprint2/val-retake.mp4")
    }

    @Test func invalidOrMissingConfigurationLeavesBundledPlaybackAvailable() {
        for cloud in [nil, "", "../elsewhere", "remote.example", "me@site", "team/asset", String(repeating: "a", count: 64)] as [String?] {
            #expect(HighlightDelivery.cloudURL(assetID: "val-retake", cloud: cloud) == nil)
        }
        #expect(HighlightDelivery.cloudURL(assetID: "../private", cloud: "team") == nil)
    }
}
