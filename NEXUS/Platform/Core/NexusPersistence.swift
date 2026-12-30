import Foundation

public nonisolated enum NexusFiles {
    // Only a Debug simulator accepts an isolated test namespace. The same
    // launch environment is reused across the player's in-test relaunch.
    public static let demoRun: UUID? = {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["NEXUS_DEMO_TEST_RUN"] {
            return UUID(uuidString: value)
        }
        #endif
        return nil
    }()

    public static func demoKey(_ original: String, run: UUID? = demoRun) -> String {
        guard let run else { return original }
        return "nexus.uitest." + run.uuidString + "." + original
    }

    public static func demoRoot(_ original: URL, run: UUID? = demoRun) -> URL {
        guard let run else { return original }
        return original.appendingPathComponent("NEXUS-UI-Tests", isDirectory: true)
            .appendingPathComponent(run.uuidString, isDirectory: true)
    }

    public static func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    public static func url(_ filename: String) throws -> URL {
        guard !filename.isEmpty, filename != ".", filename != "..",
              filename.utf8.count <= 160, filename.utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
              }) else { throw CocoaError(.fileWriteInvalidFileName) }
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: false)
        return demoRoot(base).appendingPathComponent("NEXUS-Sprint2", isDirectory: true).appendingPathComponent(filename)
    }
}

/// An immutable recipe for one file. Each read loads the latest bytes and
/// each write validates before replacement. A copied handle has no cached state.
@MainActor
public struct NexusJSONStore<Value: Codable> {
    private let fileURL: URL
    private let seed: () -> Value
    private let validate: (Value) throws -> Void

    public init(fileURL: URL, seed: @escaping () -> Value, validate: @escaping (Value) throws -> Void) {
        self.fileURL = fileURL
        self.seed = seed
        self.validate = validate
    }

    public func load() throws -> Value {
        let bytes: Data
        do { bytes = try Data(contentsOf: fileURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let value = seed()
            try validate(value)
            return value
        }
        let value = try JSONDecoder().decode(Value.self, from: bytes)
        try validate(value)
        return value
    }

    public func save(_ value: Value) throws {
        try validate(value)
        let bytes = try JSONEncoder().encode(value)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try NexusFiles.write(bytes, to: fileURL)
    }
}
