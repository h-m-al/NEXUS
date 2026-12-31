#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// During measurement SwiftUI may propose an unbounded axis. Preserve that as
/// an unspecified proposal, but never pass it to a fixed frame or layout result.
nonisolated enum LayoutDimensions {
    static func proposedWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        return max(0, width)
    }

    static func measured(_ size: CGSize, fallback: CGSize = .zero) -> CGSize {
        func length(_ value: CGFloat, _ alternative: CGFloat) -> CGFloat {
            if value.isFinite && value >= 0 { return value }
            return alternative.isFinite && alternative >= 0 ? alternative : 0
        }
        return CGSize(width: length(size.width, fallback.width), height: length(size.height, fallback.height))
    }
}
