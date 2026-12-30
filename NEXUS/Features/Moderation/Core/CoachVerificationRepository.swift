import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

// MARK: - Repository Protocol

@MainActor
protocol CoachVerificationRepository {
    func loadApplications() throws -> [CoachApplication]
    func saveApplications(_ applications: [CoachApplication]) throws
}

// MARK: - Storage Errors

nonisolated enum CoachVerificationStorageError: LocalizedError {
    case unsupportedVersion
    case invalidRecords

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            return "Unsupported coach verification storage version."

        case .invalidRecords:
            return "Coach applications contain duplicate IDs or invalid review information."
        }
    }
}

// MARK: - Storage Archive

nonisolated private struct CoachVerificationArchive: Codable {
    let schemaVersion: Int
    let applications: [CoachApplication]
}

// MARK: - Local Repository

@MainActor
final class LocalCoachVerificationRepository: CoachVerificationRepository {

    private let fileURL: URL?
    private let fileManager: FileManager

    init(
        fileURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    // MARK: - Load Applications

    func loadApplications() throws -> [CoachApplication] {

        let url = try storageURL()

        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let samples = CoachVerificationSampleData.applications()

            try saveApplications(samples)

            return samples
        }

        let archive = try JSONDecoder().decode(
            CoachVerificationArchive.self,
            from: data
        )

        guard archive.schemaVersion == 1 else {
            throw CoachVerificationStorageError.unsupportedVersion
        }

        try validate(archive.applications)

        var applications = archive.applications
        if !applications.contains(where: { $0.id == "NXC-1002" }),
           let index = applications.firstIndex(where: { $0.id == "Vortex" }) {
            applications[index].normalizeSampleReference()
        }
        return applications
    }

    // MARK: - Save Applications

    func saveApplications(
        _ applications: [CoachApplication]
    ) throws {

        try validate(applications)

        let url = try storageURL()

        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let archive = CoachVerificationArchive(
            schemaVersion: 1,
            applications: applications
        )

        let encoder = JSONEncoder()

        encoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys
        ]

        let data = try encoder.encode(archive)

        try NexusFiles.write(data, to: url)
    }

    // MARK: - Storage Location

    private func storageURL() throws -> URL {

        if let fileURL {
            return fileURL
        }

        let baseURL = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        return NexusFiles.demoRoot(baseURL)
            .appendingPathComponent(
                "NEXUS-Sprint1-Demo",
                isDirectory: true
            )
            .appendingPathComponent(
                "coach-verification-v1.json"
            )
    }

    // MARK: - Data Validation

    private func validate(
        _ applications: [CoachApplication]
    ) throws {

        let uniqueIDs = Set(applications.map(\.id))

        let validRecords = applications.allSatisfy { application in

            let hasID = !application.id
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty

            let validReview: Bool

            switch application.status {

            case .pending:
                validReview =
                    application.reviewedAt == nil &&
                    application.reviewNote == nil

            case .approved, .rejected:
                validReview = application.reviewedAt.map {
                    $0 >= application.submittedAt
                } ?? false
            }

            let hasRequiredReason = application.status != .rejected || !(application.reviewNote ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return hasID && validReview && hasRequiredReason
        }

        guard uniqueIDs.count == applications.count,
              validRecords else {
            throw CoachVerificationStorageError.invalidRecords
        }
    }
}
