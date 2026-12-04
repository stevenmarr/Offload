import Foundation

public struct SyncRule: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var sourcePath: String
    public var destinationPath: String
    public var destinationName: String
    public var algorithm: HashAlgorithm
    public var stabilitySeconds: TimeInterval
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        sourcePath: String,
        destinationPath: String,
        destinationName: String,
        algorithm: HashAlgorithm = .xxHash64,
        stabilitySeconds: TimeInterval = 2,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.destinationName = destinationName
        self.algorithm = algorithm
        self.stabilitySeconds = stabilitySeconds
        self.enabled = enabled
    }
}

public enum SyncDisposition: String, Codable, Sendable, Equatable {
    case current
    case pending
    case unstable
    case failed
}

public struct SyncFileStatus: Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public var relativePath: String
    public var disposition: SyncDisposition
    public var size: UInt64
    public var error: String?

    public init(relativePath: String, disposition: SyncDisposition, size: UInt64, error: String? = nil) {
        self.relativePath = relativePath
        self.disposition = disposition
        self.size = size
        self.error = error
    }
}

public struct SyncSnapshot: Sendable, Equatable {
    public var ruleID: UUID
    public var files: [SyncFileStatus]
    public var currentCount: Int
    public var pendingCount: Int
    public var unstableCount: Int

    public init(ruleID: UUID, files: [SyncFileStatus]) {
        self.ruleID = ruleID
        self.files = files
        currentCount = files.filter { $0.disposition == .current }.count
        pendingCount = files.filter { $0.disposition == .pending || $0.disposition == .failed }.count
        unstableCount = files.filter { $0.disposition == .unstable }.count
    }
}

/// Watches a folder and copies files only after their size has stopped changing.
public actor SyncEngine {
    private struct Observation {
        var size: UInt64
        var since: Date
    }

    private var seen: [UUID: [String: Observation]] = [:]
    private let clock: @Sendable () -> Date

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
    }

    @discardableResult
    public func scan(rule: SyncRule, journalURL: URL) async throws -> SyncSnapshot {
        let source = URL(fileURLWithPath: rule.sourcePath)
        let now = clock()
        guard POSIX.fileInfo(source.path).kind == .directory else {
            return SyncSnapshot(ruleID: rule.id, files: [])
        }
        let inventory = try SourceInventory.collect(root: source)
        var observations = seen[rule.id] ?? [:]
        var stable: [String] = []
        for file in inventory {
            if let previous = observations[file.relativePath], previous.size == file.size {
                if now.timeIntervalSince(previous.since) >= rule.stabilitySeconds {
                    stable.append(file.relativePath)
                }
            } else {
                observations[file.relativePath] = Observation(size: file.size, since: now)
            }
        }
        let known = Set(inventory.map(\.relativePath))
        observations = observations.filter { known.contains($0.key) }
        seen[rule.id] = observations

        if rule.enabled && !stable.isEmpty {
            let destination = CopyDestination(
                name: rule.destinationName,
                role: .client,
                path: rule.destinationPath
            )
            _ = try await VerifiedCopy.run(VerifiedCopyRequest(
                sourceRoot: source,
                destinations: [destination],
                algorithm: rule.algorithm,
                journalURL: journalURL,
                include: Set(stable)
            ))
        }

        let journal = loadJournal(journalURL)
        var files: [SyncFileStatus] = []
        for file in inventory {
            let record = journal?.record(for: file.relativePath)
            let verified = record?.destinations.contains { $0.state == .verified && $0.name == rule.destinationName } ?? false
            let failed = record?.destinations.first { $0.name == rule.destinationName && $0.state == .failed }
            let disposition: SyncDisposition
            if verified && POSIX.fileInfo(childURL(URL(fileURLWithPath: rule.destinationPath), relativePath: file.relativePath).path).size == file.size {
                disposition = .current
            } else if failed != nil {
                disposition = .failed
            } else if stable.contains(file.relativePath) {
                disposition = .pending
            } else {
                disposition = .unstable
            }
            files.append(SyncFileStatus(relativePath: file.relativePath, disposition: disposition, size: file.size, error: failed?.error))
        }
        return SyncSnapshot(ruleID: rule.id, files: files)
    }

    private func loadJournal(_ url: URL) -> TransferJournal? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? OffloadJSON.decode(TransferJournal.self, from: data)
    }
}
