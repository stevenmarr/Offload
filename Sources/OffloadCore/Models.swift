import Foundation

public enum OffloadVersion {
    public static let current = "1.0.0"
    public static let toolName = "Offload"
}

public enum DestinationRole: String, Codable, Sendable, Equatable, CaseIterable {
    case master
    case backup
    case client
    case other

    public var displayName: String {
        switch self {
        case .master: return "Master"
        case .backup: return "Backup"
        case .client: return "Client"
        case .other: return "Other"
        }
    }
}

public struct CopyDestination: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var role: DestinationRole
    public var path: String

    public init(id: UUID = UUID(), name: String, role: DestinationRole, path: String) {
        self.id = id
        self.name = name
        self.role = role
        self.path = path
    }

    public var root: URL { URL(fileURLWithPath: path) }
}

public enum DestFileState: String, Codable, Sendable, Equatable {
    case pending
    case copying
    case verifying
    case verified
    case failed
}

public struct DestRecord: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var role: DestinationRole
    public var state: DestFileState
    public var bytesWritten: UInt64
    public var hash: String?
    public var attempts: Int
    public var error: String?
    /// Absolute folder this copy was written under. Older journals omit it.
    public var path: String?

    public init(
        id: UUID,
        name: String,
        role: DestinationRole,
        state: DestFileState = .pending,
        bytesWritten: UInt64 = 0,
        hash: String? = nil,
        attempts: Int = 0,
        error: String? = nil,
        path: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.state = state
        self.bytesWritten = bytesWritten
        self.hash = hash
        self.attempts = attempts
        self.error = error
        self.path = path
    }

    public static func fresh(_ destination: CopyDestination) -> DestRecord {
        DestRecord(id: destination.id, name: destination.name, role: destination.role, path: destination.path)
    }
}

public enum FilePhase: String, Codable, Sendable, Equatable {
    case pending
    case copying
    case verifying
    case verified
    case partial
    case failed
}

public struct FileRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public var relativePath: String
    public var sourceSize: UInt64
    public var sourceHash: String?
    public var destinations: [DestRecord]

    public init(relativePath: String, sourceSize: UInt64, sourceHash: String? = nil, destinations: [DestRecord]) {
        self.relativePath = relativePath
        self.sourceSize = sourceSize
        self.sourceHash = sourceHash
        self.destinations = destinations
    }

    public var phase: FilePhase {
        if destinations.isEmpty { return .pending }
        if destinations.contains(where: { $0.state == .copying || $0.state == .verifying }) {
            return destinations.contains(where: { $0.state == .verifying }) && !destinations.contains(where: { $0.state == .copying })
                ? .verifying
                : .copying
        }
        let verified = destinations.allSatisfy { $0.state == .verified }
        if verified { return .verified }
        let failed = destinations.allSatisfy { $0.state == .failed }
        if failed { return .failed }
        if destinations.contains(where: { $0.state == .verified }) { return .partial }
        return .pending
    }
}

public struct TransferJournal: Codable, Sendable, Equatable {
    public var version: Int
    public var algorithm: HashAlgorithm
    public var sourceRoot: String
    public var startedAt: Date
    public var updatedAt: Date
    public var files: [FileRecord]

    public init(
        version: Int = 1,
        algorithm: HashAlgorithm,
        sourceRoot: String,
        startedAt: Date,
        updatedAt: Date,
        files: [FileRecord]
    ) {
        self.version = version
        self.algorithm = algorithm
        self.sourceRoot = sourceRoot
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.files = files
    }

    public func record(for relativePath: String) -> FileRecord? {
        files.first { $0.relativePath == relativePath }
    }
}

public struct CopySummary: Sendable, Equatable {
    public var journal: TransferJournal
    public var bytesWrittenThisRun: UInt64

    public init(journal: TransferJournal, bytesWrittenThisRun: UInt64) {
        self.journal = journal
        self.bytesWrittenThisRun = bytesWrittenThisRun
    }

    public var hasFailures: Bool {
        journal.files.contains { file in
            file.destinations.contains { $0.state == .failed }
        }
    }

    public var allVerified: Bool {
        !journal.files.isEmpty && journal.files.allSatisfy { $0.phase == .verified }
    }
}

public enum CopyEvent: Sendable, Equatable {
    case fileStarted(String)
    case fileVerified(String)
    case mismatch(path: String, destination: String, attempt: Int, expected: String, actual: String)
    case destinationFailed(path: String, destination: String, message: String)
    case retry(path: String, destination: String, attempt: Int)
}

public enum OffloadError: Error, Equatable, Sendable, CustomStringConvertible {
    case sourceMissing(String)
    case cancelled
    case interrupted
    case io(String)
    case mismatch(path: String, destination: String, expected: String, actual: String)
    case protocolError(String)
    case ftp(String)
    case http(Int, String)
    case deck(String)

    public var description: String {
        switch self {
        case .sourceMissing(let path):
            return "Source is missing: \(path)"
        case .cancelled:
            return "Cancelled"
        case .interrupted:
            return "Interrupted"
        case .io(let message):
            return message
        case .mismatch(let path, let destination, let expected, let actual):
            return "Hash mismatch for \(path) on \(destination): expected \(expected), got \(actual)"
        case .protocolError(let message):
            return message
        case .ftp(let message):
            return "FTP: \(message)"
        case .http(let code, let message):
            return "HTTP \(code): \(message)"
        case .deck(let message):
            return message
        }
    }
}

public struct ReportHeader: Codable, Sendable, Equatable {
    public var client: String
    public var show: String
    public var venue: String
    public var operatorName: String
    public var notes: String

    public init(client: String = "", show: String = "", venue: String = "", operatorName: String = "", notes: String = "") {
        self.client = client
        self.show = show
        self.venue = venue
        self.operatorName = operatorName
        self.notes = notes
    }

    public static let empty = ReportHeader()
}

public enum OffloadJSON {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Self.fractional.string(from: date))
        }
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = Self.fractional.date(from: text) ?? Self.plain.date(from: text) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognised date \(text)")
        }
        return decoder
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder().encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder().decode(type, from: data)
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

public func childURL(_ root: URL, relativePath: String) -> URL {
    relativePath.split(separator: "/").reduce(root) { partial, part in
        partial.appendingPathComponent(String(part))
    }
}

public let partialSuffix = ".offload-partial"

public func partialURL(for finalURL: URL) -> URL {
    URL(fileURLWithPath: finalURL.path + partialSuffix)
}

extension DestRecord: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, role, state, bytesWritten, hash, attempts, error, path
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        role = try container.decode(DestinationRole.self, forKey: .role)
        state = try container.decode(DestFileState.self, forKey: .state)
        bytesWritten = try container.decode(UInt64.self, forKey: .bytesWritten)
        hash = try container.decodeIfPresent(String.self, forKey: .hash)
        attempts = try container.decode(Int.self, forKey: .attempts)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        path = try container.decodeIfPresent(String.self, forKey: .path)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(role, forKey: .role)
        try container.encode(state, forKey: .state)
        try container.encode(bytesWritten, forKey: .bytesWritten)
        try container.encodeIfPresent(hash, forKey: .hash)
        try container.encode(attempts, forKey: .attempts)
        try container.encodeIfPresent(error, forKey: .error)
        try container.encodeIfPresent(path, forKey: .path)
    }
}
