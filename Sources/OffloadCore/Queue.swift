import Foundation

public enum JobPhase: String, Codable, Sendable, Equatable {
    case queued
    case running
    case paused
    case completed
    case completedWithErrors
    case failed
    case cancelled
}

public struct FileDestSnapshot: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var role: DestinationRole
    public var state: DestFileState
    public var bytesWritten: UInt64
    public var totalBytes: UInt64
    public var hash: String?
    public var error: String?

    public init(id: UUID, name: String, role: DestinationRole, state: DestFileState, bytesWritten: UInt64, totalBytes: UInt64, hash: String?, error: String?) {
        self.id = id
        self.name = name
        self.role = role
        self.state = state
        self.bytesWritten = bytesWritten
        self.totalBytes = totalBytes
        self.hash = hash
        self.error = error
    }
}

public struct FileSnapshot: Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public var relativePath: String
    public var size: UInt64
    public var phase: FilePhase
    public var sourceHash: String?
    public var destinations: [FileDestSnapshot]

    public init(relativePath: String, size: UInt64, phase: FilePhase, sourceHash: String?, destinations: [FileDestSnapshot]) {
        self.relativePath = relativePath
        self.size = size
        self.phase = phase
        self.sourceHash = sourceHash
        self.destinations = destinations
    }
}

public struct DestinationOverview: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var role: DestinationRole
    public var bytesDone: UInt64
    public var bytesTotal: UInt64
    public var bytesPerSecond: Double
    public var etaSeconds: Double?
    public var verifiedFiles: Int
    public var failedFiles: Int

    public init(id: UUID, name: String, role: DestinationRole, bytesDone: UInt64, bytesTotal: UInt64, bytesPerSecond: Double, etaSeconds: Double?, verifiedFiles: Int, failedFiles: Int) {
        self.id = id
        self.name = name
        self.role = role
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.bytesPerSecond = bytesPerSecond
        self.etaSeconds = etaSeconds
        self.verifiedFiles = verifiedFiles
        self.failedFiles = failedFiles
    }
}

public struct JobSnapshot: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var phase: JobPhase
    public var algorithm: HashAlgorithm
    public var files: [FileSnapshot]
    public var destinations: [DestinationOverview]
    public var startedAt: Date?
    public var endedAt: Date?
    public var error: String?
    public var bytesDone: UInt64
    public var bytesTotal: UInt64
    public var etaSeconds: Double?
    public var activity: [String]
    public var reportPath: String?

    public init(id: UUID, name: String, phase: JobPhase, algorithm: HashAlgorithm, files: [FileSnapshot], destinations: [DestinationOverview], startedAt: Date?, endedAt: Date?, error: String?, bytesDone: UInt64, bytesTotal: UInt64, etaSeconds: Double?, activity: [String], reportPath: String?) {
        self.id = id
        self.name = name
        self.phase = phase
        self.algorithm = algorithm
        self.files = files
        self.destinations = destinations
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.error = error
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.etaSeconds = etaSeconds
        self.activity = activity
        self.reportPath = reportPath
    }
}

public struct OffloadNote: Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case completed, error }
    public var id: UUID
    public var kind: Kind
    public var title: String
    public var message: String
    public var date: Date

    public init(id: UUID = UUID(), kind: Kind, title: String, message: String, date: Date = Date()) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.date = date
    }
}

public actor TransferQueue {
    private struct LiveJob {
        var stored: StoredJob
        var control: JobControl
        var speeds: [UUID: Double]
        var journal: TransferJournal?
    }

    public let storageDirectory: URL
    private var jobs: [UUID: LiveJob] = [:]
    private var order: [UUID] = []
    private var notes: [OffloadNote] = []
    private var pumping = false
    private var inFlight: Set<UUID> = []
    private var listeners: [UUID: AsyncStream<[JobSnapshot]>.Continuation] = [:]
    private var probe: (@Sendable (URL) async -> MediaInfo)?

    /// Used by the Mac app to fill codec, resolution, frame rate, timecode, and a thumbnail.
    /// When this is not set, reports fall back to ffprobe if that tool is installed.
    public func setMediaProbe(_ probe: @escaping @Sendable (URL) async -> MediaInfo) {
        self.probe = probe
    }

    public init(storageDirectory: URL) throws {
        self.storageDirectory = storageDirectory
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let index = storageDirectory.appendingPathComponent("jobs.json")
        if let data = try? Data(contentsOf: index),
           let stored = try? OffloadJSON.decode([StoredJob].self, from: data) {
            for var job in stored {
                if job.phase == .running || job.phase == .queued {
                    job.phase = .paused
                    job.activity.append("Paused because Offload stopped.")
                }
                let journal = Self.readJournal(in: storageDirectory, job: job)
                jobs[job.id] = LiveJob(stored: job, control: JobControl(), speeds: [:], journal: journal)
                order.append(job.id)
            }
        }
    }

    @discardableResult
    public func enqueueCopy(
        name: String,
        source: URL,
        destinations: [CopyDestination],
        algorithm: HashAlgorithm,
        header: ReportHeader,
        maxAttempts: Int = 3
    ) throws -> UUID {
        try enqueueCopy(name: name, sources: [source], destinations: destinations, algorithm: algorithm, header: header, maxAttempts: maxAttempts)
    }

    @discardableResult
    public func enqueueCopy(
        name: String,
        sources: [URL],
        destinations: [CopyDestination],
        algorithm: HashAlgorithm,
        header: ReportHeader,
        maxAttempts: Int = 3
    ) throws -> UUID {
        let resolved = try SourceInventory.resolve(sources)
        let id = UUID()
        let stored = StoredJob(
            id: id,
            name: name,
            phase: .queued,
            algorithm: algorithm,
            header: header,
            destinations: destinations,
            kind: .local(source: resolved.root.path),
            maxAttempts: maxAttempts,
            activity: ["Queued \(name)"],
            deckID: nil,
            include: resolved.include?.sorted()
        )
        jobs[id] = LiveJob(stored: stored, control: JobControl(), speeds: [:], journal: nil)
        order.append(id)
        persist()
        publish()
        ensurePump()
        return id
    }

    @discardableResult
    public func enqueueDeck(
        name: String,
        endpoint: DeckEndpoint,
        destinations: [CopyDestination],
        algorithm: HashAlgorithm,
        header: ReportHeader,
        stability: TimeInterval = 0.4,
        maxAttempts: Int = 3
    ) -> UUID {
        let id = UUID()
        let stored = StoredJob(
            id: id,
            name: name,
            phase: .queued,
            algorithm: algorithm,
            header: header,
            destinations: destinations,
            kind: .deck(endpoint: endpoint, stability: stability),
            maxAttempts: maxAttempts,
            activity: ["Queued pull from \(endpoint.name)"],
            deckID: endpoint.id,
            include: nil
        )
        jobs[id] = LiveJob(stored: stored, control: JobControl(), speeds: [:], journal: nil)
        order.append(id)
        persist()
        publish()
        ensurePump()
        return id
    }

    public func pause(_ id: UUID) async {
        guard var job = jobs[id] else { return }
        if inFlight.contains(id) {
            job.stored.phase = .paused
            job.stored.activity.append("Paused")
            jobs[id] = job
            persist()
            publish()
            await job.control.pause()
        } else if job.stored.phase == .queued {
            job.stored.phase = .paused
            job.stored.activity.append("Paused")
            jobs[id] = job
            persist()
            publish()
        }
    }

    public func resume(_ id: UUID) async {
        guard var job = jobs[id] else { return }
        if inFlight.contains(id) {
            job.stored.phase = .running
            job.stored.activity.append("Resumed")
            jobs[id] = job
            persist()
            publish()
            await job.control.resume()
            return
        }
        guard job.stored.phase == .paused || job.stored.phase == .cancelled || job.stored.phase == .failed || job.stored.phase == .completedWithErrors else { return }
        job.stored.phase = .queued
        job.stored.error = nil
        job.stored.endedAt = nil
        job.stored.activity.append("Resumed")
        job.control = JobControl()
        jobs[id] = job
        persist()
        publish()
        ensurePump()
    }

    public func cancel(_ id: UUID) async {
        guard var job = jobs[id] else { return }
        job.stored.phase = .cancelled
        job.stored.endedAt = Date()
        job.stored.activity.append("Cancelled")
        jobs[id] = job
        persist()
        publish()
        if inFlight.contains(id) {
            await job.control.cancel()
        }
    }

    /// Drops a paused, canceled, failed, or finished job from the queue.
    /// Files already written to a drive are left where they are.
    public func remove(_ id: UUID) throws {
        guard let job = jobs[id] else {
            throw OffloadError.io("That transfer is not in the queue.")
        }
        guard Self.canRemove(phase: job.stored.phase) else {
            throw OffloadError.io("Pause or cancel the transfer before removing it.")
        }
        jobs[id] = nil
        order.removeAll { $0 == id }
        persist()
        publish()
    }

    public static func canRemove(phase: JobPhase) -> Bool {
        switch phase {
        case .paused, .cancelled, .failed, .completed, .completedWithErrors:
            return true
        case .queued, .running:
            return false
        }
    }

    public func snapshot() -> [JobSnapshot] {
        order.compactMap { jobs[$0].map(Self.makeSnapshot) }
    }

    public func recentNotes() -> [OffloadNote] { notes }

    public func updates() -> AsyncStream<[JobSnapshot]> {
        AsyncStream { continuation in
            let id = UUID()
            listeners[id] = continuation
            continuation.yield(self.snapshot())
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeListener(id) }
            }
        }
    }

    public func hasActiveDeck(_ deckID: UUID) -> Bool {
        jobs.values.contains { job in
            job.stored.deckID == deckID && (job.stored.phase == .queued || job.stored.phase == .running || job.stored.phase == .paused)
        }
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    private func ensurePump() {
        if pumping { return }
        pumping = true
        Task { await self.pump() }
    }

    private func pump() async {
        while true {
            guard let id = order.first(where: { jobs[$0]?.stored.phase == .queued }) else { break }
            await run(id)
        }
        pumping = false
        if order.contains(where: { jobs[$0]?.stored.phase == .queued }) {
            ensurePump()
        }
    }

    private func run(_ id: UUID) async {
        guard var job = jobs[id], job.stored.phase == .queued else { return }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        job.stored.phase = .running
        job.stored.startedAt = job.stored.startedAt ?? Date()
        job.stored.activity.append("Started")
        jobs[id] = job
        publish()
        let control = job.control
        do {
            switch job.stored.kind {
            case .local(let source):
                var request = VerifiedCopyRequest(
                    sourceRoot: URL(fileURLWithPath: source),
                    destinations: job.stored.destinations,
                    algorithm: job.stored.algorithm,
                    journalURL: Self.journalURL(storageDirectory, id),
                    maxAttempts: job.stored.maxAttempts,
                    control: control
                )
                request.include = job.stored.include.map(Set.init)
                request.onProgress = { [weak self] journal, speeds in
                    await self?.applyProgress(id, journal: journal, speeds: speeds)
                }
                request.onEvent = { [weak self] event in
                    await self?.applyEvent(id, event)
                }
                let summary = try await VerifiedCopy.run(request)
                await finishCopy(id, summary: summary)
            case .deck(let endpoint, let stability):
                let result = try await DeckPull.pullOnce(
                    endpoint: endpoint,
                    destinations: job.stored.destinations,
                    algorithm: job.stored.algorithm,
                    directory: storageDirectory.appendingPathComponent("decks").appendingPathComponent(endpoint.id.uuidString),
                    stability: stability,
                    maxAttempts: job.stored.maxAttempts,
                    control: control
                )
                await finishDeck(id, result: result)
            }
        } catch OffloadError.cancelled {
            await mark(id, phase: .cancelled, error: nil, note: nil)
        } catch {
            let message = (error as? OffloadError)?.description ?? String(describing: error)
            await mark(id, phase: .failed, error: message, note: OffloadNote(kind: .error, title: "\(job.stored.name) failed", message: message))
        }
    }

    private func finishCopy(_ id: UUID, summary: CopySummary) async {
        guard var job = jobs[id] else { return }
        if job.stored.phase == .cancelled { persist(); publish(); return }
        job.journal = summary.journal
        let phase: JobPhase = summary.hasFailures ? .completedWithErrors : (summary.journal.files.isEmpty ? .completed : (summary.allVerified || !summary.hasFailures ? .completed : .completedWithErrors))
        let resolved: JobPhase = summary.hasFailures ? .completedWithErrors : .completed
        job.stored.phase = resolved
        job.stored.endedAt = Date()
        let media = await mediaMap(for: summary.journal)
        let report = ReportBuilder.build(
            jobName: job.stored.name,
            header: job.stored.header,
            journal: summary.journal,
            sourceDescription: summary.journal.sourceRoot,
            startedAt: job.stored.startedAt ?? summary.journal.startedAt,
            endedAt: job.stored.endedAt ?? Date(),
            outcome: resolved == .completed ? .completed : .completedWithErrors,
            media: { media[$0.relativePath] ?? MediaInfo() }
        )
        let folder = storageDirectory.appendingPathComponent("reports").appendingPathComponent(id.uuidString)
        if let paths = try? ReportArchive.write(report: report, to: folder) {
            job.stored.reportPath = paths.pdf.path
        }
        let note: OffloadNote
        if summary.hasFailures {
            note = OffloadNote(kind: .error, title: "\(job.stored.name) finished with errors", message: "One or more destinations failed verification.")
        } else {
            note = OffloadNote(kind: .completed, title: "\(job.stored.name) verified", message: "\(report.totals.verifiedFileCount) files copied and checked.")
        }
        job.stored.activity.append(note.title)
        jobs[id] = job
        notes.append(note)
        persist()
        publish()
        _ = phase
    }

    private func finishDeck(_ id: UUID, result: PullResult) async {
        guard var job = jobs[id] else { return }
        if job.stored.phase == .cancelled { persist(); publish(); return }
        let failed = !result.failed.isEmpty
        job.stored.phase = failed && result.downloaded.isEmpty && result.skipped.isEmpty ? .failed : (failed ? .completedWithErrors : .completed)
        job.stored.endedAt = Date()
        job.stored.activity.append("Downloaded \(result.downloaded.count), skipped \(result.skipped.count), recording \(result.stillRecording.count)")
        if !result.downloaded.isEmpty || !result.failed.isEmpty {
            let deckKey: String
            if case .deck(let endpoint, _) = job.stored.kind {
                deckKey = endpoint.id.uuidString
            } else {
                deckKey = id.uuidString
            }
            let journalURL = storageDirectory.appendingPathComponent("decks").appendingPathComponent(deckKey).appendingPathComponent("copy-journal.json")
            if let journal = Self.readJournal(at: journalURL) {
                job.journal = journal
                let media = await mediaMap(for: journal)
                let report = ReportBuilder.build(
                    jobName: job.stored.name,
                    header: job.stored.header,
                    journal: journal,
                    sourceDescription: result.state.model ?? job.stored.name,
                    startedAt: job.stored.startedAt ?? journal.startedAt,
                    endedAt: Date(),
                    outcome: failed ? .completedWithErrors : .completed,
                    media: { media[$0.relativePath] ?? MediaInfo() }
                )
                let folder = storageDirectory.appendingPathComponent("reports").appendingPathComponent(id.uuidString)
                if let paths = try? ReportArchive.write(report: report, to: folder) {
                    job.stored.reportPath = paths.pdf.path
                }
            }
        }
        let note: OffloadNote
        if failed {
            let detail = result.failed.map { "\($0.key): \($0.value)" }.joined(separator: " ")
            note = OffloadNote(kind: .error, title: "\(job.stored.name) had errors", message: detail)
        } else if result.downloaded.isEmpty {
            note = OffloadNote(kind: .completed, title: "\(job.stored.name) is current", message: "No new closed clips.")
        } else {
            note = OffloadNote(kind: .completed, title: "\(job.stored.name) verified", message: "\(result.downloaded.count) clips checked.")
        }
        jobs[id] = job
        if !result.downloaded.isEmpty || failed {
            notes.append(note)
        }
        persist()
        publish()
    }

    private func mark(_ id: UUID, phase: JobPhase, error: String?, note: OffloadNote?) {
        guard var job = jobs[id] else { return }
        job.stored.phase = phase
        job.stored.error = error
        job.stored.endedAt = Date()
        if let error { job.stored.activity.append(error) }
        jobs[id] = job
        if let note { notes.append(note) }
        persist()
        publish()
    }

    private func applyProgress(_ id: UUID, journal: TransferJournal, speeds: [UUID: Double]) {
        guard var job = jobs[id] else { return }
        job.journal = journal
        job.speeds = speeds
        jobs[id] = job
        publish()
    }

    private func applyEvent(_ id: UUID, _ event: CopyEvent) {
        guard var job = jobs[id] else { return }
        let line: String
        switch event {
        case .fileStarted(let path): line = "Copying \(path)"
        case .fileVerified(let path): line = "Verified \(path)"
        case .mismatch(let path, let destination, let attempt, _, _):
            line = "Mismatch on \(destination) for \(path), retry \(attempt)"
        case .destinationFailed(let path, let destination, let message):
            line = "\(destination) failed for \(path): \(message)"
        case .retry(let path, let destination, let attempt):
            line = "Retry \(attempt) \(path) → \(destination)"
        }
        job.stored.activity.append(line)
        if job.stored.activity.count > 40 {
            job.stored.activity.removeFirst(job.stored.activity.count - 40)
        }
        jobs[id] = job
        publish()
    }

    private func publish() {
        let snap = snapshot()
        for listener in listeners.values {
            listener.yield(snap)
        }
    }

    private func persist() {
        let stored = order.compactMap { jobs[$0]?.stored }
        if let data = try? OffloadJSON.encode(stored) {
            try? data.write(to: storageDirectory.appendingPathComponent("jobs.json"), options: .atomic)
        }
    }

    private static func journalURL(_ root: URL, _ id: UUID) -> URL {
        root.appendingPathComponent("jobs").appendingPathComponent(id.uuidString).appendingPathComponent("journal.json")
    }

    private static func readJournal(in root: URL, job: StoredJob) -> TransferJournal? {
        switch job.kind {
        case .local:
            return readJournal(at: journalURL(root, job.id))
        case .deck(let endpoint, _):
            return readJournal(at: root.appendingPathComponent("decks").appendingPathComponent(endpoint.id.uuidString).appendingPathComponent("copy-journal.json"))
        }
    }

    private static func readJournal(at url: URL) -> TransferJournal? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? OffloadJSON.decode(TransferJournal.self, from: data)
    }

    private func mediaMap(for journal: TransferJournal) async -> [String: MediaInfo] {
        var map: [String: MediaInfo] = [:]
        let runner = FFProbeRunner()
        for file in journal.files {
            let url = childURL(URL(fileURLWithPath: journal.sourceRoot), relativePath: file.relativePath)
            if let probe {
                map[file.relativePath] = await probe(url)
            } else {
                let info = runner.probe(file: url)
                if info.codec != nil || info.durationSeconds != nil || info.timecode != nil {
                    map[file.relativePath] = info
                }
            }
        }
        return map
    }

    private static func makeSnapshot(_ job: LiveJob) -> JobSnapshot {
        let files = job.journal?.files.map { record -> FileSnapshot in
            FileSnapshot(
                relativePath: record.relativePath,
                size: record.sourceSize,
                phase: record.phase,
                sourceHash: record.sourceHash,
                destinations: record.destinations.map {
                    FileDestSnapshot(
                        id: $0.id,
                        name: $0.name,
                        role: $0.role,
                        state: $0.state,
                        bytesWritten: $0.bytesWritten,
                        totalBytes: record.sourceSize,
                        hash: $0.hash,
                        error: $0.error
                    )
                }
            )
        } ?? []
        let destinations = job.stored.destinations.map { destination -> DestinationOverview in
            let records = files.flatMap { $0.destinations.filter { $0.id == destination.id } }
            let done = records.reduce(UInt64(0)) { $0 + $1.bytesWritten }
            let total = records.reduce(UInt64(0)) { $0 + $1.totalBytes }
            let speed = job.speeds[destination.id] ?? 0
            let remaining = total > done ? total - done : 0
            let eta = speed > 1 ? Double(remaining) / speed : nil
            return DestinationOverview(
                id: destination.id,
                name: destination.name,
                role: destination.role,
                bytesDone: done,
                bytesTotal: total,
                bytesPerSecond: speed,
                etaSeconds: eta,
                verifiedFiles: records.filter { $0.state == .verified }.count,
                failedFiles: records.filter { $0.state == .failed }.count
            )
        }
        let bytesDone = destinations.reduce(UInt64(0)) { $0 + $1.bytesDone }
        let bytesTotal = destinations.reduce(UInt64(0)) { $0 + $1.bytesTotal }
        let eta = destinations.compactMap(\.etaSeconds).max()
        return JobSnapshot(
            id: job.stored.id,
            name: job.stored.name,
            phase: job.stored.phase,
            algorithm: job.stored.algorithm,
            files: files,
            destinations: destinations,
            startedAt: job.stored.startedAt,
            endedAt: job.stored.endedAt,
            error: job.stored.error,
            bytesDone: bytesDone,
            bytesTotal: bytesTotal,
            etaSeconds: eta,
            activity: job.stored.activity,
            reportPath: job.stored.reportPath
        )
    }
}

private struct StoredJob: Codable, Sendable {
    enum Kind: Codable, Sendable {
        case local(source: String)
        case deck(endpoint: DeckEndpoint, stability: TimeInterval)
    }

    var id: UUID
    var name: String
    var phase: JobPhase
    var algorithm: HashAlgorithm
    var header: ReportHeader
    var destinations: [CopyDestination]
    var kind: Kind
    var maxAttempts: Int
    var activity: [String]
    var deckID: UUID?
    var error: String?
    var startedAt: Date?
    var endedAt: Date?
    var reportPath: String?
    var include: [String]?

    private enum CodingKeys: String, CodingKey {
        case id, name, phase, algorithm, header, destinations, kind, maxAttempts, activity, deckID, error, startedAt, endedAt, reportPath, include
    }

    init(id: UUID, name: String, phase: JobPhase, algorithm: HashAlgorithm, header: ReportHeader, destinations: [CopyDestination], kind: Kind, maxAttempts: Int, activity: [String], deckID: UUID?, error: String? = nil, startedAt: Date? = nil, endedAt: Date? = nil, reportPath: String? = nil, include: [String]? = nil) {
        self.id = id
        self.name = name
        self.phase = phase
        self.algorithm = algorithm
        self.header = header
        self.destinations = destinations
        self.kind = kind
        self.maxAttempts = maxAttempts
        self.activity = activity
        self.deckID = deckID
        self.error = error
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.reportPath = reportPath
        self.include = include
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        phase = try container.decode(JobPhase.self, forKey: .phase)
        algorithm = try container.decode(HashAlgorithm.self, forKey: .algorithm)
        header = try container.decode(ReportHeader.self, forKey: .header)
        destinations = try container.decode([CopyDestination].self, forKey: .destinations)
        kind = try container.decode(Kind.self, forKey: .kind)
        maxAttempts = try container.decode(Int.self, forKey: .maxAttempts)
        activity = try container.decode([String].self, forKey: .activity)
        deckID = try container.decodeIfPresent(UUID.self, forKey: .deckID)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        reportPath = try container.decodeIfPresent(String.self, forKey: .reportPath)
        include = try container.decodeIfPresent([String].self, forKey: .include)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(phase, forKey: .phase)
        try container.encode(algorithm, forKey: .algorithm)
        try container.encode(header, forKey: .header)
        try container.encode(destinations, forKey: .destinations)
        try container.encode(kind, forKey: .kind)
        try container.encode(maxAttempts, forKey: .maxAttempts)
        try container.encode(activity, forKey: .activity)
        try container.encodeIfPresent(deckID, forKey: .deckID)
        try container.encodeIfPresent(error, forKey: .error)
        try container.encodeIfPresent(startedAt, forKey: .startedAt)
        try container.encodeIfPresent(endedAt, forKey: .endedAt)
        try container.encodeIfPresent(reportPath, forKey: .reportPath)
        try container.encodeIfPresent(include, forKey: .include)
    }
}
