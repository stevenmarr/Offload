import Foundation

public struct VerifiedCopyRequest: Sendable {
    public var sourceRoot: URL
    public var destinations: [CopyDestination]
    public var algorithm: HashAlgorithm
    public var journalURL: URL
    public var chunkSize: Int
    public var maxAttempts: Int
    /// Stop after this many source bytes have been read in this run and leave a resumable journal.
    public var maxBytesThisRun: UInt64?
    /// When set, only these relative paths are copied. Already-journaled files outside the set are left untouched.
    public var include: Set<String>?
    public var control: JobControl
    /// Test hook. Attempt numbers start at 1. Return the bytes that should hit the drive.
    public var chunkTransform: (@Sendable (_ destinationID: UUID, _ attempt: Int, _ data: Data) -> Data)?
    public var onProgress: (@Sendable (TransferJournal, [UUID: Double]) async -> Void)?
    public var onEvent: (@Sendable (CopyEvent) async -> Void)?

    public init(
        sourceRoot: URL,
        destinations: [CopyDestination],
        algorithm: HashAlgorithm = .xxHash64,
        journalURL: URL,
        chunkSize: Int = 8 * 1024 * 1024,
        maxAttempts: Int = 3,
        maxBytesThisRun: UInt64? = nil,
        include: Set<String>? = nil,
        control: JobControl = JobControl(),
        chunkTransform: (@Sendable (UUID, Int, Data) -> Data)? = nil,
        onProgress: (@Sendable (TransferJournal, [UUID: Double]) async -> Void)? = nil,
        onEvent: (@Sendable (CopyEvent) async -> Void)? = nil
    ) {
        self.sourceRoot = sourceRoot
        self.destinations = destinations
        self.algorithm = algorithm
        self.journalURL = journalURL
        self.chunkSize = max(1, chunkSize)
        self.maxAttempts = max(1, maxAttempts)
        self.maxBytesThisRun = maxBytesThisRun
        self.include = include
        self.control = control
        self.chunkTransform = chunkTransform
        self.onProgress = onProgress
        self.onEvent = onEvent
    }
}

public enum VerifiedCopy {
    public static func run(_ request: VerifiedCopyRequest) async throws -> CopySummary {
        let rootInfo = POSIX.fileInfo(request.sourceRoot.path)
        guard rootInfo.kind == .directory else {
            throw OffloadError.sourceMissing(request.sourceRoot.path)
        }
        let inventory = try SourceInventory.collect(root: request.sourceRoot).filter { file in
            request.include?.contains(file.relativePath) ?? true
        }
        var journal = try loadOrMake(request: request, inventory: inventory)
        var bytesWrittenThisRun: UInt64 = 0
        var speeds: [UUID: SpeedSample] = [:]
        var sourceBytesThisRun: UInt64 = 0

        do {
            for index in journal.files.indices {
                if let include = request.include, !include.contains(journal.files[index].relativePath) {
                    continue
                }
                try await checkpoint(request, journal: &journal)
                if let limit = request.maxBytesThisRun, sourceBytesThisRun >= limit {
                    try save(journal, to: request.journalURL)
                    throw OffloadError.interrupted
                }
                let written = try await transferFile(
                    request: request,
                    journal: &journal,
                    index: index,
                    speeds: &speeds,
                    sourceBytesThisRun: &sourceBytesThisRun
                )
                bytesWrittenThisRun &+= written
                try save(journal, to: request.journalURL)
                if let onProgress = request.onProgress {
                    await onProgress(journal, speeds.mapValues(\.bytesPerSecond))
                }
            }
        } catch {
            journal.updatedAt = Date()
            try? save(journal, to: request.journalURL)
            throw error
        }

        journal.updatedAt = Date()
        try save(journal, to: request.journalURL)
        return CopySummary(journal: journal, bytesWrittenThisRun: bytesWrittenThisRun)
    }

    private static func transferFile(
        request: VerifiedCopyRequest,
        journal: inout TransferJournal,
        index: Int,
        speeds: inout [UUID: SpeedSample],
        sourceBytesThisRun: inout UInt64
    ) async throws -> UInt64 {
        var written: UInt64 = 0
        let relative = journal.files[index].relativePath
        let sourceURL = childURL(request.sourceRoot, relativePath: relative)
        let info = POSIX.fileInfo(sourceURL.path)
        guard info.kind == .file else {
            for destIndex in journal.files[index].destinations.indices {
                if journal.files[index].destinations[destIndex].state != .verified {
                    journal.files[index].destinations[destIndex].state = .failed
                    journal.files[index].destinations[destIndex].error = "Source file is missing"
                }
            }
            return 0
        }
        for destIndex in journal.files[index].destinations.indices
            where journal.files[index].destinations[destIndex].state == .verified {
            guard let destination = request.destinations.first(where: { $0.id == journal.files[index].destinations[destIndex].id }) else {
                continue
            }
            let final = childURL(destination.root, relativePath: relative)
            let existing = POSIX.fileInfo(final.path)
            if existing.kind != .file || existing.size != info.size {
                journal.files[index].destinations[destIndex].state = .pending
                journal.files[index].destinations[destIndex].bytesWritten = 0
                journal.files[index].destinations[destIndex].hash = nil
                journal.files[index].destinations[destIndex].error = nil
            }
        }
        if journal.files[index].sourceSize != info.size {
            journal.files[index].sourceSize = info.size
            journal.files[index].sourceHash = nil
            for destIndex in journal.files[index].destinations.indices where journal.files[index].destinations[destIndex].state != .pending {
                let dest = journal.files[index].destinations[destIndex]
                let final = childURL(URL(fileURLWithPath: destinationPath(request, id: dest.id)), relativePath: relative)
                try? FileManager.default.removeItem(at: partialURL(for: final))
                journal.files[index].destinations[destIndex].state = .pending
                journal.files[index].destinations[destIndex].bytesWritten = 0
                journal.files[index].destinations[destIndex].hash = nil
                journal.files[index].destinations[destIndex].attempts = 0
                journal.files[index].destinations[destIndex].error = nil
            }
        }

        if request.onEvent != nil {
            await request.onEvent?(.fileStarted(relative))
        }

        var passes = 0
        while passes <= request.maxAttempts {
            passes += 1
            let pending = pendingIndexes(journal.files[index], maxAttempts: request.maxAttempts)
            if pending.isEmpty { break }
            for destIndex in pending {
                journal.files[index].destinations[destIndex].state = .copying
            }
            let streamed = try await stream(
                request: request,
                journal: &journal,
                index: index,
                pending: pending,
                speeds: &speeds,
                sourceBytesThisRun: &sourceBytesThisRun
            )
            written &+= streamed
            try await verify(
                request: request,
                journal: &journal,
                index: index,
                pending: pending
            )
            let stillPending = pendingIndexes(journal.files[index], maxAttempts: request.maxAttempts)
            if stillPending.isEmpty { break }
        }

        if journal.files[index].phase == .verified {
            await request.onEvent?(.fileVerified(relative))
        }
        return written
    }

    private static func pendingIndexes(_ file: FileRecord, maxAttempts: Int) -> [Int] {
        file.destinations.indices.filter { index in
            let dest = file.destinations[index]
            switch dest.state {
            case .verified:
                return false
            case .failed:
                return dest.attempts < maxAttempts
            case .pending, .copying, .verifying:
                return true
            }
        }
    }

    private static func stream(
        request: VerifiedCopyRequest,
        journal: inout TransferJournal,
        index: Int,
        pending: [Int],
        speeds: inout [UUID: SpeedSample],
        sourceBytesThisRun: inout UInt64
    ) async throws -> UInt64 {
        let file = journal.files[index]
        let sourceURL = childURL(request.sourceRoot, relativePath: file.relativePath)
        var writers: [Writer] = []
        for destIndex in pending {
            let dest = file.destinations[destIndex]
            guard let destination = request.destinations.first(where: { $0.id == dest.id }) else { continue }
            let final = childURL(destination.root, relativePath: file.relativePath)
            let partial = partialURL(for: final)
            do {
                try FileManager.default.createDirectory(
                    at: final.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let fd = try POSIX.openWrite(partial.path)
                let onDisk = POSIX.fileInfo(partial.path).size
                var offset = dest.bytesWritten
                if onDisk < offset { offset = onDisk }
                try POSIX.truncate(fd, to: offset)
                writers.append(Writer(index: destIndex, id: dest.id, fd: fd, offset: offset, attempt: dest.attempts + 1))
            } catch {
                journal.files[index].destinations[destIndex].state = .failed
                journal.files[index].destinations[destIndex].attempts += 1
                journal.files[index].destinations[destIndex].error = error.localizedDescription
                await request.onEvent?(.destinationFailed(
                    path: file.relativePath,
                    destination: dest.name,
                    message: error.localizedDescription
                ))
            }
        }
        defer {
            for writer in writers {
                POSIX.sync(writer.fd)
                POSIX.close(writer.fd)
            }
        }
        if writers.isEmpty { return 0 }

        let offsets = writers.map(\.offset)
        let commonStart: UInt64 = Set(offsets).count == 1 ? (offsets.first ?? 0) : 0
        let hasher = makeStreamingHasher(request.algorithm)
        if journal.files[index].sourceHash == nil && commonStart > 0 {
            try updateHasher(hasher, file: sourceURL, offset: 0, count: commonStart, chunkSize: request.chunkSize)
        }
        let fd = try POSIX.openRead(sourceURL.path)
        defer { POSIX.close(fd) }
        try POSIX.seek(fd, to: commonStart)
        var position = commonStart
        var written: UInt64 = 0
        let target = journal.files[index].sourceSize

        while position < target {
            try await checkpoint(request, journal: &journal)
            if let limit = request.maxBytesThisRun, sourceBytesThisRun >= limit {
                persistWriters(writers, journal: &journal, index: index)
                try save(journal, to: request.journalURL)
                throw OffloadError.interrupted
            }
            let ask = Int(min(UInt64(request.chunkSize), target - position))
            guard let chunk = try POSIX.read(fd, max: ask), !chunk.isEmpty else {
                throw OffloadError.io("Source ended early: \(file.relativePath)")
            }
            if journal.files[index].sourceHash == nil {
                hasher.update(chunk)
            }
            let chunkCount = UInt64(chunk.count)
            let results = await writeChunk(
                chunk: chunk,
                at: position,
                writers: writers,
                transform: request.chunkTransform
            )
            for result in results {
                switch result {
                case .wrote(let id, let count):
                    if let writerIndex = writers.firstIndex(where: { $0.id == id }) {
                        writers[writerIndex].offset += count
                        written += count
                        let sample = speeds[id, default: SpeedSample()]
                        speeds[id] = sample.advanced(by: count)
                    }
                case .failed(let id, let message):
                    if let writerIndex = writers.firstIndex(where: { $0.id == id }) {
                        let destIndex = writers[writerIndex].index
                        writers[writerIndex].failed = true
                        journal.files[index].destinations[destIndex].state = .failed
                        journal.files[index].destinations[destIndex].attempts += 1
                        journal.files[index].destinations[destIndex].error = message
                        journal.files[index].destinations[destIndex].bytesWritten = writers[writerIndex].offset
                        let name = journal.files[index].destinations[destIndex].name
                        await request.onEvent?(.destinationFailed(path: file.relativePath, destination: name, message: message))
                    }
                }
            }
            position += chunkCount
            sourceBytesThisRun += chunkCount
            persistWriters(writers, journal: &journal, index: index)
            journal.updatedAt = Date()
            try save(journal, to: request.journalURL)
            if let onProgress = request.onProgress {
                await onProgress(journal, speeds.mapValues(\.bytesPerSecond))
            }
            if writers.allSatisfy(\.failed) { break }
        }

        if position >= target && journal.files[index].sourceHash == nil {
            journal.files[index].sourceHash = hasher.finalize()
        }
        persistWriters(writers, journal: &journal, index: index)
        return written
    }

    private static func writeChunk(
        chunk: Data,
        at position: UInt64,
        writers: [Writer],
        transform: (@Sendable (UUID, Int, Data) -> Data)?
    ) async -> [WriteResult] {
        await withTaskGroup(of: WriteResult.self) { group in
            for writer in writers where !writer.failed {
                let id = writer.id
                let fd = writer.fd
                let offset = writer.offset
                let attempt = writer.attempt
                let payload = transform?(id, attempt, chunk) ?? chunk
                group.addTask {
                    if position < offset {
                        return .wrote(id, 0)
                    }
                    if position > offset {
                        return .failed(id, "Resume offset fell behind the source read")
                    }
                    do {
                        try POSIX.write(fd, data: payload, at: position)
                        return .wrote(id, UInt64(payload.count))
                    } catch {
                        return .failed(id, error.localizedDescription)
                    }
                }
            }
            var results: [WriteResult] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
    }

    private static func verify(
        request: VerifiedCopyRequest,
        journal: inout TransferJournal,
        index: Int,
        pending: [Int]
    ) async throws {
        guard let expected = journal.files[index].sourceHash else { return }
        let relative = journal.files[index].relativePath
        for destIndex in pending {
            if journal.files[index].destinations[destIndex].state == .failed { continue }
            if journal.files[index].destinations[destIndex].bytesWritten < journal.files[index].sourceSize {
                continue
            }
            guard let destination = request.destinations.first(where: { $0.id == journal.files[index].destinations[destIndex].id }) else {
                continue
            }
            let final = childURL(destination.root, relativePath: relative)
            let partial = partialURL(for: final)
            journal.files[index].destinations[destIndex].state = .verifying
            let actual: String
            do {
                actual = try hashFile(at: partial, using: request.algorithm, chunkSize: request.chunkSize)
            } catch {
                journal.files[index].destinations[destIndex].state = .failed
                journal.files[index].destinations[destIndex].attempts += 1
                journal.files[index].destinations[destIndex].error = error.localizedDescription
                continue
            }
            if actual != expected {
                try? FileManager.default.removeItem(at: partial)
                let attempt = journal.files[index].destinations[destIndex].attempts + 1
                journal.files[index].destinations[destIndex].attempts = attempt
                journal.files[index].destinations[destIndex].bytesWritten = 0
                journal.files[index].destinations[destIndex].hash = actual
                let name = journal.files[index].destinations[destIndex].name
                if attempt >= request.maxAttempts {
                    journal.files[index].destinations[destIndex].state = .failed
                    journal.files[index].destinations[destIndex].error =
                        "Hash mismatch: expected \(expected), got \(actual)"
                    await request.onEvent?(.destinationFailed(
                        path: relative,
                        destination: name,
                        message: "Hash mismatch: expected \(expected), got \(actual)"
                    ))
                } else {
                    journal.files[index].destinations[destIndex].state = .pending
                    journal.files[index].destinations[destIndex].error = "Hash mismatch, retrying"
                    await request.onEvent?(.mismatch(
                        path: relative,
                        destination: name,
                        attempt: attempt,
                        expected: expected,
                        actual: actual
                    ))
                    await request.onEvent?(.retry(path: relative, destination: name, attempt: attempt + 1))
                }
                continue
            }
            if POSIX.fileInfo(final.path).kind == .file {
                try? FileManager.default.removeItem(at: final)
            }
            do {
                try FileManager.default.moveItem(at: partial, to: final)
            } catch {
                journal.files[index].destinations[destIndex].state = .failed
                journal.files[index].destinations[destIndex].error = error.localizedDescription
                continue
            }
            journal.files[index].destinations[destIndex].state = .verified
            journal.files[index].destinations[destIndex].hash = actual
            journal.files[index].destinations[destIndex].error = nil
            journal.files[index].destinations[destIndex].bytesWritten = journal.files[index].sourceSize
        }
    }

    private static func persistWriters(_ writers: [Writer], journal: inout TransferJournal, index: Int) {
        for writer in writers where !writer.failed {
            journal.files[index].destinations[writer.index].bytesWritten = writer.offset
            if journal.files[index].destinations[writer.index].state != .verified {
                journal.files[index].destinations[writer.index].state = .copying
            }
        }
    }

    private static func checkpoint(_ request: VerifiedCopyRequest, journal: inout TransferJournal) async throws {
        do {
            try await request.control.checkpoint()
        } catch {
            journal.updatedAt = Date()
            try? save(journal, to: request.journalURL)
            throw error
        }
    }

    private static func destinationPath(_ request: VerifiedCopyRequest, id: UUID) -> String {
        request.destinations.first { $0.id == id }?.path ?? ""
    }

    private static func loadOrMake(request: VerifiedCopyRequest, inventory: [SourceFile]) throws -> TransferJournal {
        var journal: TransferJournal
        if POSIX.fileInfo(request.journalURL.path).kind == .file,
           let data = try? Data(contentsOf: request.journalURL),
           let existing = try? OffloadJSON.decode(TransferJournal.self, from: data),
           existing.algorithm == request.algorithm {
            journal = existing
        } else {
            journal = TransferJournal(
                algorithm: request.algorithm,
                sourceRoot: request.sourceRoot.path,
                startedAt: Date(),
                updatedAt: Date(),
                files: []
            )
        }
        var existing = Dictionary(uniqueKeysWithValues: journal.files.map { ($0.relativePath, $0) })
        var merged: [FileRecord] = []
        for file in inventory {
            if var record = existing.removeValue(forKey: file.relativePath) {
                for destination in request.destinations {
                    if let index = record.destinations.firstIndex(where: { $0.id == destination.id }) {
                        if record.destinations[index].path == nil {
                            record.destinations[index].path = destination.path
                        }
                    } else {
                        record.destinations.append(.fresh(destination))
                    }
                }
                merged.append(record)
            } else {
                merged.append(FileRecord(
                    relativePath: file.relativePath,
                    sourceSize: file.size,
                    destinations: request.destinations.map(DestRecord.fresh)
                ))
            }
        }
        for leftover in existing.values.sorted(by: { $0.relativePath < $1.relativePath }) {
            merged.append(leftover)
        }
        journal.files = merged
        journal.updatedAt = Date()
        try save(journal, to: request.journalURL)
        return journal
    }

    static func save(_ journal: TransferJournal, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try OffloadJSON.encode(journal)
        try data.write(to: url, options: .atomic)
    }
}

private struct Writer: Sendable {
    var index: Int
    var id: UUID
    var fd: Int32
    var offset: UInt64
    var attempt: Int
    var failed: Bool = false
}

private enum WriteResult: Sendable {
    case wrote(UUID, UInt64)
    case failed(UUID, String)
}

private struct SpeedSample: Sendable {
    var bytesPerSecond: Double = 0
    var bytes: UInt64 = 0
    var started: TimeInterval = 0

    func advanced(by count: UInt64) -> SpeedSample {
        var copy = self
        let now = Date().timeIntervalSinceReferenceDate
        if started == 0 { copy.started = now }
        copy.bytes = bytes &+ count
        let elapsed = now - copy.started
        if elapsed > 0.05 {
            copy.bytesPerSecond = Double(copy.bytes) / elapsed
        }
        return copy
    }
}
