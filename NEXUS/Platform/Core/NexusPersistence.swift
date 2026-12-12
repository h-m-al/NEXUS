import Foundation

public nonisolated enum NexusFiles {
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
        return base.appendingPathComponent("NEXUS-Sprint2", isDirectory: true).appendingPathComponent(filename)
    }
}

@MainActor
public final class NexusJSONStore<Value: Codable> {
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
