import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

// A small boundary between UI logic and storage. A Firebase implementation can
// replace this local demo later; no Firebase connection is claimed in this sprint.
@MainActor
protocol ModerationRepository {
    func loadReports() throws -> [ModerationReport]
    func reportsForReview(cached: [ModerationReport]) throws -> [ModerationReport]
    func saveReports(_ reports: [ModerationReport]) throws
}

extension ModerationRepository {
    // A repository with a single in-memory owner can review its loaded snapshot.
    func reportsForReview(cached: [ModerationReport]) throws -> [ModerationReport] { cached }
}

nonisolated enum ModerationStorageError: LocalizedError {
    case unsupportedVersion
    case invalidRecords

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            return "This local demo file uses an unsupported version. It has not been overwritten."
        case .invalidRecords:
            return "The local reports contain duplicate IDs or inconsistent review dates. The file has not been overwritten."
        }
    }
}

nonisolated private struct ModerationArchive: Codable {
    let schemaVersion: Int
    let reports: [ModerationReport]
}

@MainActor
final class LocalModerationRepository: ModerationRepository {
    private let fileURL: URL?
    private let fileManager: FileManager

    // Tests supply a temporary URL. The app uses its own Application Support folder.
    init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    // Intake and other scenes can write the file between displaying and submitting a decision.
    func reportsForReview(cached: [ModerationReport]) throws -> [ModerationReport] { try loadReports() }

    func loadReports() throws -> [ModerationReport] {
        let url = try storageURL()
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let samples = ModerationSampleData.reports()
            try saveReports(samples)
            return samples
        }

        // A malformed file produces an error instead of silently replacing data.
        let archive = try JSONDecoder().decode(ModerationArchive.self, from: data)
        guard archive.schemaVersion == 1 else {
            throw ModerationStorageError.unsupportedVersion
        }
        try validate(archive.reports)
        return archive.reports
    }

    func saveReports(_ reports: [ModerationReport]) throws {
        try validate(reports)
        let url = try storageURL()
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let archive = ModerationArchive(schemaVersion: 1, reports: reports)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(archive)
        try NexusFiles.write(data, to: url)
    }

    private func storageURL() throws -> URL {
        if let fileURL { return fileURL }
        let baseURL = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return NexusFiles.demoRoot(baseURL).appendingPathComponent("NEXUS-Sprint1-Demo", isDirectory: true)
            .appendingPathComponent("moderation-reports-v1.json")
    }

    private func validate(_ reports: [ModerationReport]) throws {
        let uniqueIDs = Set(reports.map(\.id))
        let validRecords = reports.allSatisfy { report in
            let hasID = !report.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let validReviewDate: Bool
            if report.status == .pending {
                validReviewDate = report.reviewedAt == nil && report.decisionReason == nil
            } else {
                validReviewDate = report.reviewedAt.map {
                    $0 >= report.reportedAt
                } ?? false
            }
            return hasID && validReviewDate
        }
        guard uniqueIDs.count == reports.count && validRecords else {
            throw ModerationStorageError.invalidRecords
        }
    }
}
