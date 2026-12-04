import Foundation

public struct DeckEndpoint: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case hyperDeck
        case kiPro
    }

    public var id: UUID
    public var kind: Kind
    public var name: String
    public var host: String
    public var controlPort: UInt16
    public var ftpPort: UInt16
    public var username: String
    public var password: String

    public init(
        id: UUID = UUID(),
        kind: Kind,
        name: String,
        host: String,
        controlPort: UInt16,
        ftpPort: UInt16 = 21,
        username: String = "anonymous",
        password: String = "offload"
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.host = host
        self.controlPort = controlPort
        self.ftpPort = ftpPort
        self.username = username
        self.password = password
    }
}

public struct PullResult: Equatable, Sendable {
    public var downloaded: [String]
    public var skipped: [String]
    public var stillRecording: [String]
    public var failed: [String: String]
    public var state: RemoteDeckState

    public init(downloaded: [String] = [], skipped: [String] = [], stillRecording: [String] = [], failed: [String: String] = [:], state: RemoteDeckState) {
        self.downloaded = downloaded
        self.skipped = skipped
        self.stillRecording = stillRecording
        self.failed = failed
        self.state = state
    }
}

public enum DeckPull {
    public static func fetchState(_ endpoint: DeckEndpoint, timeout: TimeInterval = 8) throws -> RemoteDeckState {
        switch endpoint.kind {
        case .hyperDeck:
            let client = try HyperDeckClient.connect(host: endpoint.host, port: endpoint.controlPort, timeout: timeout)
            defer { client.close() }
            return try client.snapshot(timeout: timeout)
        case .kiPro:
            return try KiProClient.snapshot(host: endpoint.host, port: endpoint.controlPort, timeout: timeout)
        }
    }

    public static func pullOnce(
        endpoint: DeckEndpoint,
        destinations: [CopyDestination],
        algorithm: HashAlgorithm = .xxHash64,
        directory: URL,
        stability: TimeInterval = 0,
        maxAttempts: Int = 3,
        control: JobControl = JobControl(),
        onProgress: (@Sendable (String, UInt64) async -> Void)? = nil
    ) async throws -> PullResult {
        let state = try fetchState(endpoint)
        var result = PullResult(state: state)
        result.stillRecording = RecordStateDetector().recordingClips(in: state).map(\.name)
        if endpoint.kind == .kiPro && state.phase != .recording {
            try KiProClient.setMediaStateDataLAN(
                host: endpoint.host,
                port: endpoint.controlPort,
                currentlyRecording: false
            )
        }
        let staging = directory.appendingPathComponent("staging")
        let journalURL = directory.appendingPathComponent("copy-journal.json")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var detector = RecordStateDetector(transferred: try loadLedger(directory))
        let closed = detector.closedClips(in: state)
        var include: [(RemoteClip, UInt64)] = []

        for clip in closed {
            try await control.checkpoint()
            do {
                let size = try fileSize(endpoint, path: clip.remotePath)
                if stability > 0 {
                    try await Task.sleep(nanoseconds: UInt64(stability * 1_000_000_000))
                    let again = try fileSize(endpoint, path: clip.remotePath)
                    if again != size {
                        result.stillRecording.append(clip.name)
                        continue
                    }
                }
                if detector.isTransferred(path: clip.remotePath, bytes: size) {
                    result.skipped.append(clip.name)
                    continue
                }
                let local = childURL(staging, relativePath: clip.remotePath)
                try await receive(endpoint: endpoint, clip: clip, size: size, to: local, algorithm: algorithm, maxAttempts: maxAttempts, control: control, onProgress: onProgress)
                include.append((clip, size))
            } catch {
                result.failed[clip.name] = (error as? OffloadError)?.description ?? String(describing: error)
            }
        }

        if !include.isEmpty {
            do {
                let summary = try await VerifiedCopy.run(VerifiedCopyRequest(
                    sourceRoot: staging,
                    destinations: destinations,
                    algorithm: algorithm,
                    journalURL: journalURL,
                    maxAttempts: maxAttempts,
                    include: Set(include.map(\.0.remotePath)),
                    control: control
                ))
                for (clip, size) in include {
                    let name = clip.name
                    let record = summary.journal.record(for: clip.remotePath)
                    let verified = record?.destinations.allSatisfy { $0.state == .verified } ?? false
                    if verified {
                        detector.markTransferred(path: clip.remotePath, bytes: size)
                        result.downloaded.append(name)
                    } else {
                        let message = record?.destinations.compactMap(\.error).joined(separator: "; ") ?? "Verification failed"
                        result.failed[name] = message.isEmpty ? "Verification failed" : message
                    }
                }
            } catch {
                let message = (error as? OffloadError)?.description ?? String(describing: error)
                for (clip, _) in include {
                    result.failed[clip.name] = message
                }
            }
        }
        try saveLedger(detector.transferred, to: directory)
        return result
    }

    private static func fileSize(_ endpoint: DeckEndpoint, path: String) throws -> UInt64 {
        switch endpoint.kind {
        case .hyperDeck:
            let ftp = try FTPClient.connect(host: endpoint.host, port: endpoint.ftpPort, username: endpoint.username, password: endpoint.password)
            defer { ftp.close() }
            return try ftp.size(of: path)
        case .kiPro:
            return try KiProClient.fileSize(host: endpoint.host, port: endpoint.controlPort, path: path)
        }
    }

    private static func receive(
        endpoint: DeckEndpoint,
        clip: RemoteClip,
        size: UInt64,
        to url: URL,
        algorithm: HashAlgorithm,
        maxAttempts: Int,
        control: JobControl,
        onProgress: (@Sendable (String, UInt64) async -> Void)?
    ) async throws {
        var attempt = 0
        var lastError = "Download failed"
        while attempt < maxAttempts {
            attempt += 1
            try await control.checkpoint()
            let existing = POSIX.fileInfo(url.path)
            var offset: UInt64 = 0
            if existing.kind == .file && existing.size < size {
                offset = existing.size
            } else if existing.kind == .file && existing.size != size {
                try? FileManager.default.removeItem(at: url)
            } else if existing.kind == .file && existing.size == size {
                offset = size
            }
            let hasher = makeStreamingHasher(algorithm)
            if offset > 0 && offset < size {
                try updateHasher(hasher, file: url, offset: 0, count: offset, chunkSize: 1024 * 1024)
            }
            if offset < size {
            let consume: (Data) -> Void = { chunk in
                hasher.update(chunk)
            }
                switch endpoint.kind {
                case .hyperDeck:
                    let ftp = try FTPClient.connect(host: endpoint.host, port: endpoint.ftpPort, username: endpoint.username, password: endpoint.password)
                    try ftp.download(path: clip.remotePath, to: url, offset: offset, onChunk: consume)
                    ftp.close()
                case .kiPro:
                    try KiProClient.download(host: endpoint.host, port: endpoint.controlPort, path: clip.remotePath, to: url, offset: offset, onChunk: consume)
                }
            }
            let streamed = offset == size ? try hashFile(at: url, using: algorithm) : hasher.finalize()
            let reread = try hashFile(at: url, using: algorithm)
            if streamed == reread && POSIX.fileInfo(url.path).size == size {
                await onProgress?(clip.name, size)
                return
            }
            lastError = "Read-after-write mismatch for \(clip.name)"
            try? FileManager.default.removeItem(at: url)
        }
        throw OffloadError.deck(lastError)
    }

    public static func transferredClips(in directory: URL) -> [TransferredClip] {
        (try? loadLedger(directory)) ?? []
    }

    private static func loadLedger(_ directory: URL) throws -> [TransferredClip] {
        let url = directory.appendingPathComponent("ledger.json")
        guard POSIX.fileInfo(url.path).kind == .file else { return [] }
        return try OffloadJSON.decode([TransferredClip].self, from: Data(contentsOf: url))
    }

    private static func saveLedger(_ clips: [TransferredClip], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try OffloadJSON.encode(clips).write(to: directory.appendingPathComponent("ledger.json"), options: .atomic)
    }
}
