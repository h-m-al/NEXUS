import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

/// Private, short-lived previews and conversions only. A forced termination
/// skips deinit/defer. Complete the previous-session sweep exactly once,
/// before any writer in this process can create its first file.
nonisolated enum ClipScratch {
    private static let directory = NexusFiles.demoRoot(FileManager.default.temporaryDirectory)
        .appendingPathComponent("NexusTransientMedia", isDirectory: true)
    private static let swept: Void = {
        #if os(iOS)
        try? clearStaleFiles(in: directory)
        #endif
    }()

    static func prepareAtLaunch() async {
        await Task.detached(priority: .utility) { _ = swept }.value
    }

    static func workspace() throws -> URL {
        _ = swept
        let manager = FileManager.default
        #if os(iOS)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        #else
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        #endif
        let attributes = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink == false else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return directory
    }

    static func exportURL() throws -> URL {
        try workspace().appendingPathComponent("nexus-export-" + UUID().uuidString + ".mp4")
    }

    static func clearStaleFiles(in folder: URL) throws {
        guard folder.isFileURL, folder.lastPathComponent == "NexusTransientMedia" else { return }
        let metadata = try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard metadata.isDirectory == true, metadata.isSymbolicLink == false else { return }
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
        for item in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
            let name = item.lastPathComponent
            guard let prefix = ["nexus-play-", "nexus-export-"].first(where: { name.hasPrefix($0) }),
                  name.hasSuffix(".mp4"),
                  let id = UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(4))),
                  name == prefix + id.uuidString + ".mp4",
                  let values = try? item.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false else { continue }
            try? manager.removeItem(at: item)
        }
    }
}

/// A player owns one unguessable, temporary file. Releasing the last reference
/// also removes the file after an interrupted preparation or a cancelled view.
nonisolated final class TemporaryPlaybackFile: Sendable {
    let url: URL

    private init(_ bytes: Data, in folder: URL) throws {
        let dest = folder.appendingPathComponent("nexus-play-" + UUID().uuidString + ".mp4")
        #if os(iOS)
        let flags: Data.WritingOptions = [.withoutOverwriting, .completeFileProtection]
        #else
        let flags: Data.WritingOptions = .withoutOverwriting
        #endif
        try bytes.write(to: dest, options: flags)
        url = dest
    }

    static func prepare(_ data: Data, folder: URL? = nil) async throws -> TemporaryPlaybackFile {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try TemporaryPlaybackFile(data, in: folder ?? ClipScratch.workspace())
        }
        let value = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
        return value
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
