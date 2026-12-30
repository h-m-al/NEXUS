import CoreGraphics
import CoreTransferable
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

nonisolated private enum AvatarThumbnail {
    static let maximumDimension = 384

    static func image(from source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func archived(_ data: Data) -> CGImage? {
        guard data.count <= 96 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              (1...maximumDimension).contains(width), (1...maximumDimension).contains(height) else { return nil }
        return image(from: source)
    }
}

nonisolated struct AvatarTransfer: Transferable {
    let jpeg: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let size = try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 40 * 1024 * 1024,
                  let source = CGImageSourceCreateWithURL(received.file as CFURL, nil) else {
                throw CommunityError.invalidPhoto
            }
            guard let image = AvatarThumbnail.image(from: source) else {
                throw CommunityError.invalidPhoto
            }
            for quality in [0.78, 0.5] {
                let result = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(result as CFMutableData,
                                                                  UTType.jpeg.identifier as CFString, 1, nil) else { break }
                // Encode pixels only. Source metadata (including location) is never copied.
                CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(dest), result.length <= 96 * 1024 {
                    return Self(jpeg: result as Data)
                }
            }
            throw CommunityError.invalidPhoto
        }
    }
}

struct AvatarPortrait: View {
    let data: Data?
    let name: String
    @ScaledMetric(relativeTo: .title) private var size = 56.0

    @State private var portrait: CGImage?

    var body: some View {
        Group {
            if let portrait {
                Image(decorative: portrait, scale: 1).resizable().scaledToFill()
            } else {
                ZStack {
                    Circle().fill(NexusTheme.raised)
                    Text(String(name.prefix(1)).uppercased())
                        .font(.title.bold()).foregroundStyle(NexusTheme.accent)
                }
            }
        }
        .frame(width: min(84, size), height: min(84, size)).clipShape(Circle())
        .overlay { Circle().strokeBorder(NexusTheme.accent.opacity(0.32), lineWidth: 1).allowsHitTesting(false) }
        .task(id: data) {
            portrait = nil
            guard let data else { return }
            let image = await Task.detached(priority: .userInitiated) { AvatarThumbnail.archived(data) }.value
            if !Task.isCancelled { portrait = image }
        }
        .accessibilityLabel("Profile photo for \(name)")
    }
}
