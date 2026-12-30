import Foundation

/// Decodes SSE frames across arbitrary URLSession chunk boundaries, including split UTF-8 and CRLF.
nonisolated struct LoungeEventDecoder {
    struct Frame: Equatable { let name: String; let data: Data }
    private let limit: Int
    private var line = Data()
    private var bytesInFrame = 0
    private var dataLines: [String] = []
    private var name = ""
    private var previousCR = false
    private var firstLine = true

    init(limit: Int = 1_048_576) { self.limit = limit }

    mutating func append(_ chunk: Data, onFrame: (Frame) throws -> Void) throws {
        for byte in chunk {
            if previousCR {
                previousCR = false
                if byte == 10 { continue }
            }
            if byte == 10 || byte == 13 {
                previousCR = byte == 13
                try endLine(onFrame: onFrame)
            } else {
                bytesInFrame += 1
                guard bytesInFrame <= limit else { throw LoungeStreamIssue.tooLarge }
                line.append(byte)
            }
        }
    }

    private mutating func endLine(onFrame: (Frame) throws -> Void) throws {
        guard var value = String(data: line, encoding: .utf8) else { throw LoungeStreamIssue.invalidEvent }
        if firstLine, value.hasPrefix("\u{FEFF}") { value.removeFirst() }
        line.removeAll(keepingCapacity: true)
        firstLine = false
        if value.isEmpty {
            if !dataLines.isEmpty {
                try onFrame(Frame(name: name.isEmpty ? "message" : name, data: Data(dataLines.joined(separator: "\n").utf8)))
            }
            dataLines.removeAll(keepingCapacity: true)
            name = ""
            bytesInFrame = 0
            return
        }
        if value.first == ":" { return }
        let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let raw = parts.count == 2 ? parts[1] : ""
        let text = raw.first == " " ? String(raw.dropFirst()) : String(raw)
        switch parts[0] {
        case "event": name = text
        case "data": dataLines.append(text)
        default: break
        }
    }
}

nonisolated enum LoungeStreamIssue: LocalizedError, Equatable {
    case disconnected, denied, credentialExpired, invalidEvent, tooLarge, unsafeRedirect
    var errorDescription: String? {
        switch self {
        case .disconnected: "The lounge connection was interrupted."
        case .denied: "This account can no longer read the lounge."
        case .credentialExpired: "The session expired. Sign in again."
        case .invalidEvent: "The database sent an invalid membership update."
        case .tooLarge: "This room exceeds the supported membership snapshot size."
        case .unsafeRedirect: "The database redirected outside the configured lounge."
        }
    }
}

nonisolated struct LoungeRoster: Equatable, Sendable {
    let members: Set<String>
    let currentUser: String
    var joined: Bool { members.contains(currentUser) }
}

nonisolated struct LoungeRosterReducer {
    private struct Change: Decodable {
        enum Payload: Decodable {
            case empty, flag(Bool), map([String: Bool?])
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if value.decodeNil() { self = .empty }
                else if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
                else { self = .map(try value.decode([String: Bool?].self)) }
            }
        }
        let path: String
        let data: Payload
    }

    private var members = Set<String>()
    private var initialized = false
    let currentUser: String

    init(currentUser: String) { self.currentUser = currentUser }

    mutating func apply(_ frame: LoungeEventDecoder.Frame) throws -> LoungeRoster? {
        switch frame.name {
        case "keep-alive": return nil
        case "cancel":
            let reason = try? JSONDecoder().decode(String.self, from: frame.data)
            throw reason?.lowercased().contains("too large") == true ? LoungeStreamIssue.tooLarge : .denied
        case "auth_revoked": throw LoungeStreamIssue.credentialExpired
        case "put", "patch": break
        default: return nil
        }
        guard let change = try? JSONDecoder().decode(Change.self, from: frame.data),
              initialized || (frame.name == "put" && change.path == "/") else { throw LoungeStreamIssue.invalidEvent }
        if change.path == "/" {
            if frame.name == "put" { members.removeAll(keepingCapacity: true) }
            switch change.data {
            case .empty where frame.name == "put": break
            case .map(let changes):
                for (key, flag) in changes { try update(key, flag: flag) }
            default: throw LoungeStreamIssue.invalidEvent
            }
        } else {
            guard frame.name == "put", change.path.first == "/" else { throw LoungeStreamIssue.invalidEvent }
            let member = String(change.path.dropFirst())
            switch change.data {
            case .empty: try update(member, flag: nil)
            case .flag(let flag): try update(member, flag: flag)
            case .map: throw LoungeStreamIssue.invalidEvent
            }
        }
        initialized = true
        return LoungeRoster(members: members, currentUser: currentUser)
    }

    private mutating func update(_ member: String, flag: Bool?) throws {
        guard !member.isEmpty, member.utf8.count <= 128, flag != false,
              member.rangeOfCharacter(from: CharacterSet(charactersIn: "/.$#[]").union(.controlCharacters)) == nil else {
            throw LoungeStreamIssue.invalidEvent
        }
        if flag == true {
            members.insert(member)
            guard members.count <= 4096 else { throw LoungeStreamIssue.tooLarge }
        } else { members.remove(member) }
    }
}
