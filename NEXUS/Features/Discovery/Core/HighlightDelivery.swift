import Foundation

/// Only the four team-owned catalogue assets may be resolved through the public video CDN.
nonisolated enum HighlightDelivery {
    static func cloudURL(assetID: String, cloud: String?) -> URL? {
        guard let cloud, (1...63).contains(cloud.utf8.count),
              cloud.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              ["val-retake", "ow-peel", "apex-ring", "rl-backboard"].contains(assetID) else { return nil }
        return URL(string: "https://res.cloudinary.com/\(cloud)/video/upload/nexus/sprint2/\(assetID).mp4")
    }
}
