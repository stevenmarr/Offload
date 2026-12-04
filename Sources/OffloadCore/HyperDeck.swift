import Foundation

public struct HyperDeckClip: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var startTimecode: String?
    public var durationTimecode: String?
    public var inTimecode: String?
    public var outTimecode: String?

    public init(
        id: Int,
        name: String,
        startTimecode: String? = nil,
        durationTimecode: String? = nil,
        inTimecode: String? = nil,
        outTimecode: String? = nil
    ) {
        self.id = id
        self.name = name
        self.startTimecode = startTimecode
        self.durationTimecode = durationTimecode
        self.inTimecode = inTimecode
        self.outTimecode = outTimecode
    }
}

public struct HyperDeckTransport: Equatable, Sendable {
    public var status: String
    public var speed: Int
    public var slotID: String?
    public var clipID: String?
    public var timecode: String?
    public var displayTimecode: String?
    public var videoFormat: String?

    public init(
        status: String,
        speed: Int = 0,
        slotID: String? = nil,
        clipID: String? = nil,
        timecode: String? = nil,
        displayTimecode: String? = nil,
        videoFormat: String? = nil
    ) {
        self.status = status
        self.speed = speed
        self.slotID = slotID
        self.clipID = clipID
        self.timecode = timecode
        self.displayTimecode = displayTimecode
        self.videoFormat = videoFormat
    }

    public var phase: TransportPhase {
        switch status.lowercased() {
        case "record": return .recording
        case "play", "forward", "rewind", "jog", "shuttle": return .playing
        case "preview": return .preview
        case "stopped": return .stopped
        default: return .unknown
        }
    }
}

public struct HyperDeckMessage: Equatable, Sendable {
    public var code: Int
    public var text: String
    public var fields: [String: String]
    public var rows: [String]

    public init(code: Int, text: String, fields: [String: String] = [:], rows: [String] = []) {
        self.code = code
        self.text = text
        self.fields = fields
        self.rows = rows
    }
}

public enum HyperDeckParser {
    public static func messages(in text: String) -> [HyperDeckMessage] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .compactMap(parseBlock)
    }

    public static func parseBlock(_ block: String) -> HyperDeckMessage? {
        let lines = block
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first else { return nil }
        let pieces = first.split(separator: " ", maxSplits: 1).map(String.init)
        guard let code = Int(pieces[0]), pieces[0].count == 3 else { return nil }
        var fields: [String: String] = [:]
        var rows: [String] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if Int(key) != nil {
                rows.append(line)
            } else {
                fields[key.lowercased()] = String(value)
            }
        }
        return HyperDeckMessage(code: code, text: pieces.count > 1 ? pieces[1] : "", fields: fields, rows: rows)
    }

    public static func parseClipLine(_ line: String) -> HyperDeckClip? {
        guard let colon = line.firstIndex(of: ":"), let id = Int(line[..<colon].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        let tokens = rest.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return nil }
        if tokens.count >= 5 && tokens.prefix(4).allSatisfy(isTimecode) {
            return HyperDeckClip(
                id: id,
                name: tokens.dropFirst(4).joined(separator: " "),
                startTimecode: tokens[0],
                durationTimecode: tokens[1],
                inTimecode: tokens[2],
                outTimecode: tokens[3]
            )
        }
        if tokens.count >= 3 && isTimecode(tokens[tokens.count - 1]) && isTimecode(tokens[tokens.count - 2]) {
            return HyperDeckClip(
                id: id,
                name: tokens.dropLast(2).joined(separator: " "),
                startTimecode: tokens[tokens.count - 2],
                durationTimecode: tokens[tokens.count - 1]
            )
        }
        return HyperDeckClip(id: id, name: rest)
    }

    public static func isTimecode(_ text: String) -> Bool {
        let parts = text.replacingOccurrences(of: ";", with: ":").split(separator: ":")
        return parts.count == 4 && parts.allSatisfy { $0.count == 2 && Int($0) != nil }
    }

    public static func transport(from message: HyperDeckMessage) -> HyperDeckTransport {
        HyperDeckTransport(
            status: message.fields["status"] ?? "unknown",
            speed: Int(message.fields["speed"] ?? "") ?? 0,
            slotID: message.fields["slot id"],
            clipID: message.fields["clip id"],
            timecode: message.fields["timecode"],
            displayTimecode: message.fields["display timecode"],
            videoFormat: message.fields["video format"]
        )
    }

    public static func clips(from message: HyperDeckMessage) -> [HyperDeckClip] {
        message.rows.compactMap(parseClipLine)
    }

    public static func remoteState(transport: HyperDeckTransport, clips: [HyperDeckClip], model: String?) -> RemoteDeckState {
        let active: String? = {
            guard transport.phase == .recording, let clipID = transport.clipID, clipID != "none" else { return nil }
            return clips.first { String($0.id) == clipID }?.name
        }()
        let remote = clips.map { clip in
            RemoteClip(
                id: String(clip.id),
                name: clip.name,
                remotePath: clip.name,
                duration: clip.durationTimecode,
                timecode: clip.startTimecode,
                videoFormat: transport.videoFormat,
                isRecording: active == clip.name
            )
        }
        let detail = [transport.displayTimecode, transport.videoFormat].compactMap { $0 }.joined(separator: "  ")
        return RemoteDeckState(
            phase: transport.phase,
            activeClipPath: active,
            clips: remote,
            model: model,
            detail: detail.isEmpty ? nil : detail
        )
    }
}

public final class HyperDeckClient: @unchecked Sendable {
    private let connection: TCPConnection
    private var buffer = Data()

    public init(connection: TCPConnection) {
        self.connection = connection
    }

    public static func connect(host: String, port: UInt16, timeout: TimeInterval = 8) throws -> HyperDeckClient {
        let connection = try TCPConnection.connect(host: host, port: port, timeout: timeout)
        let client = HyperDeckClient(connection: connection)
        _ = try client.readMessage(timeout: timeout)
        return client
    }

    public func close() { connection.close() }

    @discardableResult
    public func command(_ line: String, timeout: TimeInterval = 8) throws -> HyperDeckMessage {
        try connection.send(Data((line + "\r\n").utf8))
        while true {
            let message = try readMessage(timeout: timeout)
            if (500..<600).contains(message.code) { continue }
            if message.code >= 100 && message.code < 200 {
                throw OffloadError.protocolError("HyperDeck \(message.code) \(message.text)")
            }
            return message
        }
    }

    public func transport(timeout: TimeInterval = 8) throws -> HyperDeckTransport {
        HyperDeckParser.transport(from: try command("transport info", timeout: timeout))
    }

    public func clips(timeout: TimeInterval = 8) throws -> [HyperDeckClip] {
        let message = try command("clips get: version: 2", timeout: timeout)
        let parsed = HyperDeckParser.clips(from: message)
        if !parsed.isEmpty { return parsed }
        let fallback = try command("clips get", timeout: timeout)
        return HyperDeckParser.clips(from: fallback)
    }

    public func snapshot(timeout: TimeInterval = 8) throws -> RemoteDeckState {
        let info = try command("device info", timeout: timeout)
        let transport = try transport(timeout: timeout)
        let clips = try clips(timeout: timeout)
        return HyperDeckParser.remoteState(transport: transport, clips: clips, model: info.fields["model"])
    }

    private func readMessage(timeout: TimeInterval) throws -> HyperDeckMessage {
        while true {
            if let message = popMessage() { return message }
            let chunk = try connection.receive(max: 16_384, timeout: timeout)
            if chunk.isEmpty {
                throw OffloadError.protocolError("HyperDeck closed the connection")
            }
            buffer.append(chunk)
        }
    }

    private func popMessage() -> HyperDeckMessage? {
        let separators = [Data([0x0D, 0x0A, 0x0D, 0x0A]), Data([0x0A, 0x0A])]
        guard let found = separators.compactMap({ buffer.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else {
            return nil
        }
        let block = buffer.subdata(in: buffer.startIndex..<found.upperBound)
        buffer.removeSubrange(buffer.startIndex..<found.upperBound)
        let text = String(decoding: block, as: UTF8.self)
        return HyperDeckParser.messages(in: text).first
    }
}

public final class MockHyperDeck: @unchecked Sendable {
    public let port: UInt16
    private let listener: TCPListener
    private let lock = NSLock()
    private var stopped = false
    private var status = "stopped"
    private var clipID = "none"
    private var timecode = "00:00:00:00"
    private var format = "1080p25"
    private var clips: [HyperDeckClip] = []
    private let queue = DispatchQueue(label: "offload.mock.hyperdeck")

    public init() throws {
        listener = try TCPListener(bindPort: 0)
        port = listener.port
        queue.async { [weak self] in self?.serve() }
    }

    public func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        listener.close()
    }

    public func setTransport(status: String, clipID: Int?, timecode: String = "00:00:00:00", format: String = "1080p25") {
        lock.lock()
        self.status = status
        self.clipID = clipID.map(String.init) ?? "none"
        self.timecode = timecode
        self.format = format
        lock.unlock()
    }

    public func setClips(_ clips: [HyperDeckClip]) {
        lock.lock()
        self.clips = clips
        lock.unlock()
    }

    private func serve() {
        while !isStopped {
            do {
                let connection = try listener.accept(timeout: 0.3)
                session(connection)
            } catch {
                continue
            }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func session(_ connection: TCPConnection) {
        do {
            try connection.send(Data("500 connection info:\r\nprotocol version: 1.11\r\nmodel: Offload Mock HyperDeck\r\n\r\n".utf8))
            var buffer = Data()
            while !isStopped {
                let chunk = try connection.receive(max: 4096, timeout: 30)
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let line = popLine(&buffer) {
                    let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { continue }
                    try connection.send(Data(reply(to: text).utf8))
                    if text == "quit" {
                        connection.close()
                        return
                    }
                }
            }
        } catch {
            connection.close()
        }
    }

    private func reply(to command: String) -> String {
        let lower = command.lowercased()
        if lower == "transport info" {
            lock.lock()
            let body = [
                "208 transport info:",
                "status: \(status)",
                "speed: 0",
                "slot id: 1",
                "clip id: \(clipID)",
                "display timecode: \(timecode)",
                "timecode: \(timecode)",
                "video format: \(format)",
                "loop: false"
            ].joined(separator: "\r\n") + "\r\n\r\n"
            lock.unlock()
            return body
        }
        if lower.hasPrefix("clips get") {
            lock.lock()
            let rows = clips.map { clip in
                let start = clip.startTimecode ?? "00:00:00:00"
                let duration = clip.durationTimecode ?? "00:00:00:00"
                let `in` = clip.inTimecode ?? start
                let out = clip.outTimecode ?? duration
                return "\(clip.id): \(start) \(duration) \(`in`) \(out) \(clip.name)\r\n"
            }.joined()
            let count = clips.count
            lock.unlock()
            return "205 clips info:\r\nclip count: \(count)\r\n\(rows)\r\n"
        }
        if lower == "device info" {
            return "204 device info:\r\nprotocol version: 1.11\r\nmodel: Offload Mock HyperDeck\r\n\r\n"
        }
        if lower == "quit" {
            return "200 ok\r\n\r\n"
        }
        return "200 ok\r\n\r\n"
    }

    private func popLine(_ buffer: inout Data) -> String? {
        let separators = [Data([0x0A]), Data([0x0D])]
        guard let found = separators.compactMap({ buffer.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else {
            return nil
        }
        let line = buffer.subdata(in: buffer.startIndex..<found.lowerBound)
        var end = found.upperBound
        if found.upperBound < buffer.endIndex {
            let next = buffer[found.upperBound]
            if (buffer[found.lowerBound] == 0x0D && next == 0x0A) || (buffer[found.lowerBound] == 0x0A && next == 0x0D) {
                end = buffer.index(after: found.upperBound)
            }
        }
        buffer.removeSubrange(buffer.startIndex..<end)
        return String(decoding: line, as: UTF8.self)
    }
}
