import Foundation
#if canImport(SwiftUI)
import Observation
#endif

public nonisolated enum NexusPersona: String, Codable, CaseIterable, Sendable {
    case player, coach, admin
}

nonisolated enum InterfaceAppearance: String, Codable, CaseIterable {
    case dark, light, system
}

nonisolated struct DeviceSettings: Codable, Equatable {
    let version: Int
    var appearance: InterfaceAppearance
    var personalized: Bool
    var discoverable: Bool
    var acceptsMessages: Bool
    var unreadBadge: Bool
    var muteVideo: Bool
    var joinMuted: Bool
    var reduceEffects: Bool

    static let standard = Self(version: 1, appearance: .dark, personalized: true, discoverable: true,
                               acceptsMessages: true, unreadBadge: true, muteVideo: true, joinMuted: true,
                               reduceEffects: false)
}

@MainActor
struct DeviceSettingsRepository {
    let directory: URL?

    init(directory: URL? = nil) { self.directory = directory }

    private func store(for persona: NexusPersona) throws -> NexusJSONStore<DeviceSettings> {
        let name = "settings-" + persona.rawValue + "-v1.json"
        let url: URL
        if let directory { url = directory.appendingPathComponent(name) }
        else { url = try NexusFiles.url(name) }
        return NexusJSONStore(fileURL: url, seed: { .standard }, validate: {
            guard $0.version == 1 else { throw CocoaError(.coderReadCorrupt) }
        })
    }

    func read(_ persona: NexusPersona) throws -> DeviceSettings { try store(for: persona).load() }

    func update<V>(_ persona: NexusPersona, key: WritableKeyPath<DeviceSettings, V>, to value: V) throws -> DeviceSettings {
        let storage = try store(for: persona)
        var current = try storage.load()
        current[keyPath: key] = value
        try storage.save(current)
        return current
    }

    func reset(_ persona: NexusPersona) throws { try store(for: persona).save(.standard) }
}

extension Notification.Name {
    static let nexusDeviceSettingsChanged = Self("NEXUS.deviceSettingsChanged")
}

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class DeviceSettingsModel {
    let persona: NexusPersona
    let repository: DeviceSettingsRepository
    private(set) var values: DeviceSettings = .standard
    private(set) var unavailable = false
    var error: String?

    init(persona: NexusPersona, repository: DeviceSettingsRepository? = nil, loadImmediately: Bool = true) {
        self.persona = persona
        self.repository = repository ?? DeviceSettingsRepository()
        unavailable = !loadImmediately
        if loadImmediately { refresh() }
    }

    func refresh() {
        do {
            values = try repository.read(persona)
            unavailable = false
            error = nil
        } catch {
            unavailable = true
            self.error = "Preferences could not be read. Retry or restore this role’s preferences."
        }
    }

    func set<V>(_ key: WritableKeyPath<DeviceSettings, V>, _ value: V) {
        do {
            values = try repository.update(persona, key: key, to: value)
            NotificationCenter.default.post(name: .nexusDeviceSettingsChanged, object: persona.rawValue)
            unavailable = false
            error = nil
        } catch {
            refresh()
            if !unavailable { self.error = "The preference could not be saved. Your previous settings are preserved." }
        }
    }

    func reset() {
        do {
            try repository.reset(persona)
            refresh()
            NotificationCenter.default.post(name: .nexusDeviceSettingsChanged, object: persona.rawValue)
        }
        catch { self.error = "Preferences could not be restored." }
    }

    func canReceive(_ id: String) throws -> Bool {
        guard let role = NexusPersona(rawValue: id), role != .admin else { return false }
        return try repository.read(role).acceptsMessages
    }

    func showsTeammate(_ id: String) -> Bool {
        guard let role = NexusPersona(rawValue: id), role != .admin else { return false }
        return (try? repository.read(role).discoverable) == true
    }
}

/// One installation-wide preference. Demo roles used to keep independent files.
/// A missing file must not be confused with a real saved choice of System.
@MainActor
enum StudioAppearance {
    static var key: String { NexusFiles.demoKey("nexus.display.appearance.v2") }

    @discardableResult
    static func migrate(defaults: UserDefaults = .standard, active: NexusPersona? = nil,
                        directory: URL? = nil) -> InterfaceAppearance {
        if let saved = defaults.string(forKey: key).flatMap(InterfaceAppearance.init(rawValue:)) {
            return saved
        }
        var candidates: [(NexusPersona, Date, InterfaceAppearance)] = []
        for role in NexusPersona.allCases {
            let file = "settings-" + role.rawValue + "-v1.json"
            guard let url = directory?.appendingPathComponent(file) ?? (try? NexusFiles.url(file)),
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  let stored = try? DeviceSettingsRepository(directory: directory).read(role) else { continue }
            candidates.append((role, modified, stored.appearance))
        }
        let value = candidates.first { $0.0 == active }?.2 ?? candidates.max { $0.1 < $1.1 }?.2 ?? .dark
        defaults.set(value.rawValue, forKey: key)
        return value
    }
}
