import Foundation
import Testing
@testable import NexusDiscoveryCore

struct TemporaryPlaybackTests {
    @Test func crashRecoveryOnlyRemovesCanonicalMediaInThePrivateDirectory() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let folder = root.appendingPathComponent("NexusTransientMedia", isDirectory: true)
        let nested = folder.appendingPathComponent("nexus-play-" + UUID().uuidString + ".mp4", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let preview = folder.appendingPathComponent("nexus-play-" + UUID().uuidString + ".mp4")
        let export = folder.appendingPathComponent("nexus-export-" + UUID().uuidString + ".mp4")
        let keep = [root.appendingPathComponent(preview.lastPathComponent),
                    nested.appendingPathComponent(export.lastPathComponent),
                    folder.appendingPathComponent("nexus-play-preview.mp4"),
                    folder.appendingPathComponent(UUID().uuidString + ".mp4"),
                    folder.appendingPathComponent("nexus-play-" + UUID().uuidString + ".jpg")]
        let bytes = Data([31, 32, 33])
        for url in keep + [preview, export] { try bytes.write(to: url) }
        try ClipScratch.clearStaleFiles(in: root)
        #expect(manager.fileExists(atPath: preview.path))
        try ClipScratch.clearStaleFiles(in: folder)
        try ClipScratch.clearStaleFiles(in: folder)
        #expect(!manager.fileExists(atPath: preview.path) && !manager.fileExists(atPath: export.path))
        for url in keep { #expect(try Data(contentsOf: url) == bytes) }
    }

    @Test func aSecondWindowCannotCleanUpAnActivePlayback() async throws {
        let data = Data("active stream".utf8)
        let file = try await TemporaryPlaybackFile.prepare(data)
        await ClipScratch.prepareAtLaunch()
        #expect(try Data(contentsOf: file.url) == data)
        let output = try ClipScratch.exportURL()
        #expect(output.deletingLastPathComponent() == file.url.deletingLastPathComponent())
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func temporaryVideosAreDistinctAndDeletedWhenReleased() async throws {
        let bytes = Data("private disposable video buffer".utf8)
        var first: TemporaryPlaybackFile? = try await .prepare(bytes)
        var second: TemporaryPlaybackFile? = try await .prepare(bytes)
        let a = try #require(first?.url)
        let b = try #require(second?.url)
        #expect(a != b)
        #expect(try Data(contentsOf: a) == bytes)
        first = nil
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(try Data(contentsOf: b) == bytes)
        second = nil
        #expect(!FileManager.default.fileExists(atPath: b.path))
    }

    @Test func cancelledPreparationReturnsNoPlaybackFile() async throws {
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TemporaryPlaybackFile.prepare(Data([1,2,3]))
        }
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
    }
}
