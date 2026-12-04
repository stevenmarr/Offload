import Foundation

public struct KiProParameter: Equatable, Sendable {
    public var id: String
    public var value: String
    public var valueName: String

    public init(id: String, value: String, valueName: String) {
        self.id = id
        self.value = value
        self.valueName = valueName
    }
}

public enum KiProClient {
    public static func parameter(host: String, port: UInt16, id: String, timeout: TimeInterval = 8) throws -> KiProParameter {
        let path = "/config?action=get&paramid=\(id)"
        let reply = try HTTPClient.get(host: host, port: port, path: path, timeout: timeout)
        guard reply.status == 200 else { throw OffloadError.http(reply.status, path) }
        return try parseParameter(reply.body, fallbackID: id)
    }

    public static func clips(host: String, port: UInt16, timeout: TimeInterval = 8) throws -> [RemoteClip] {
        let path = "/clips?action=get_clips"
        let reply = try HTTPClient.get(host: host, port: port, path: path, timeout: timeout)
        guard reply.status == 200 else { throw OffloadError.http(reply.status, path) }
        return try parseClips(reply.body)
    }

    public static func snapshot(host: String, port: UInt16, timeout: TimeInterval = 8) throws -> RemoteDeckState {
        let transport = try parameter(host: host, port: port, id: "eParamID_TransportState", timeout: timeout)
        let phase = phase(from: transport)
        var current: String?
        if let clip = try? parameter(host: host, port: port, id: "eParamID_CurrentClipName", timeout: timeout) {
            current = clip.valueName.isEmpty ? clip.value : clip.valueName
            if current?.isEmpty == true { current = nil }
        }
        var clips = try clips(host: host, port: port, timeout: timeout)
        if phase == .recording {
            if current == nil {
                current = clips.first(where: \.isRecording)?.remotePath
            }
            clips = clips.map { clip in
                var copy = clip
                if clip.remotePath == current || clip.name == current || clip.id == current {
                    copy.isRecording = true
                }
                return copy
            }
        }
        return RemoteDeckState(
            phase: phase,
            activeClipPath: phase == .recording ? current : nil,
            clips: clips,
            model: "Ki Pro",
            detail: transport.valueName.isEmpty ? transport.value : transport.valueName
        )
    }

    /// Switches the recorder into the documented Data-LAN file transfer mode.
    /// Refuses while a channel is recording — that transition aborts record on the Ki Pro.
    public static func setMediaStateDataLAN(host: String, port: UInt16, currentlyRecording: Bool, timeout: TimeInterval = 8) throws {
        if currentlyRecording {
            throw OffloadError.deck("Refusing to switch the Ki Pro into Data-LAN while it is recording.")
        }
        let path = "/config?action=set&paramid=eParamID_MediaState&value=1"
        let reply = try HTTPClient.get(host: host, port: port, path: path, timeout: timeout)
        guard reply.status == 200 else { throw OffloadError.http(reply.status, path) }
    }

    public static func fileSize(host: String, port: UInt16, path: String, timeout: TimeInterval = 8) throws -> UInt64 {
        try HTTPClient.contentLength(host: host, port: port, path: mediaPath(path), timeout: timeout)
    }

    public static func download(host: String, port: UInt16, path: String, to url: URL, offset: UInt64, onChunk: ((Data) -> Void)? = nil) throws {
        try HTTPClient.download(host: host, port: port, path: mediaPath(path), to: url, offset: offset, onChunk: onChunk)
    }

    public static func mediaPath(_ file: String) -> String {
        let trimmed = file.hasPrefix("/") ? String(file.dropFirst()) : file
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        return "/media/\(encoded)"
    }

    public static func phase(from parameter: KiProParameter) -> TransportPhase {
        let name = parameter.valueName.lowercased()
        if name == "recording" || (name.contains("record") && !name.contains("play") && !name.contains("command")) {
            return .recording
        }
        if name.contains("play") || name.contains("forward") || name.contains("rewind") || name.contains("reverse") {
            return .playing
        }
        if name == "idle" || name == "stopped" || name.contains("pause") || name.contains("stop") {
            return .stopped
        }
        return .unknown
    }

    static func parseParameter(_ data: Data, fallbackID: String) throws -> KiProParameter {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return parameter(from: object, fallbackID: fallbackID)
        }
        if let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], let first = list.first {
            return parameter(from: first, fallbackID: fallbackID)
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw OffloadError.deck("Empty Ki Pro parameter \(fallbackID)") }
        return KiProParameter(id: fallbackID, value: text, valueName: text)
    }

    private static func parameter(from object: [String: Any], fallbackID: String) -> KiProParameter {
        let id = (object["name"] as? String) ?? (object["param_id"] as? String) ?? fallbackID
        let value = string(object["value"])
        let valueName = (object["value_name"] as? String) ?? ""
        return KiProParameter(id: id, value: value, valueName: valueName.isEmpty ? value : valueName)
    }

    static func parseClips(_ data: Data) throws -> [RemoteClip] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OffloadError.deck("Ki Pro clip list was not JSON")
        }
        let rows = (object["clips"] as? [[String: Any]]) ?? []
        return rows.map { row in
            let name = (row["clipname"] as? String) ?? (row["name"] as? String) ?? "clip"
            let filename = (row["filename"] as? String) ?? defaultFilename(name)
            let recording = (row["recording"] as? Bool) ?? false
            return RemoteClip(
                id: name,
                name: name,
                remotePath: filename,
                bytes: uint(row["size"]),
                duration: row["duration"] as? String,
                timecode: row["timecode"] as? String,
                videoFormat: (row["video_format"] as? String) ?? (row["format"] as? String),
                codec: row["codec"] as? String,
                isRecording: recording
            )
        }
    }

    private static func defaultFilename(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix(".mov") || lower.hasSuffix(".mp4") || lower.hasSuffix(".mxf") { return name }
        return name + ".mov"
    }

    private static func string(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    private static func uint(_ value: Any?) -> UInt64? {
        if let number = value as? NSNumber { return number.uint64Value }
        if let text = value as? String { return UInt64(text) }
        return nil
    }
}

public final class MockKiPro: @unchecked Sendable {
    public let port: UInt16
    private let server: MockHTTPServer
    private let state = State()

    public init() throws {
        let state = self.state
        server = try MockHTTPServer { request in
            state.reply(to: request)
        }
        port = server.port
    }

    public func stop() { server.stop() }

    public func setTransport(valueName: String, value: String = "0") {
        state.lock.lock()
        state.transportName = valueName
        state.transportValue = value
        state.lock.unlock()
    }

    public func setCurrentClip(_ name: String) {
        state.lock.lock()
        state.currentClip = name
        state.lock.unlock()
    }

    public func setClips(_ clips: [[String: Any]]) {
        let data = (try? JSONSerialization.data(withJSONObject: ["clips": clips])) ?? Data("{\"clips\":[]}".utf8)
        state.lock.lock()
        state.clipsBody = data
        state.lock.unlock()
    }

    public func setFile(filename: String, data: Data) {
        state.lock.lock()
        state.files[filename] = data
        state.lock.unlock()
    }

    public func paths() -> [String] { server.requests().map(\.path) }

    public func mediaStateChanges() -> Int {
        state.lock.lock(); defer { state.lock.unlock() }
        return state.mediaStateSets
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var transportName = "Idle"
        var transportValue = "0"
        var currentClip = ""
        var clipsBody = Data("{\"clips\":[]}".utf8)
        var files: [String: Data] = [:]
        var mediaStateSets = 0

        func reply(to request: HTTPRequest) -> HTTPReply {
            lock.lock()
            defer { lock.unlock() }
            let path = request.path
            if path.contains("eParamID_MediaState") && path.contains("action=set") {
                mediaStateSets += 1
                return HTTPReply(status: 200, body: Data("{\"value\":\"1\",\"value_name\":\"Data - LAN\"}".utf8))
            }
            if path.contains("eParamID_TransportState") {
                let body = "{\"param_id\":\"eParamID_TransportState\",\"value\":\"\(transportValue)\",\"value_name\":\"\(transportName)\"}"
                return HTTPReply(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8))
            }
            if path.contains("eParamID_CurrentClipName") {
                let body = "{\"param_id\":\"eParamID_CurrentClipName\",\"value\":\"\(currentClip)\",\"value_name\":\"\(currentClip)\"}"
                return HTTPReply(status: 200, body: Data(body.utf8))
            }
            if path.hasPrefix("/clips") {
                return HTTPReply(status: 200, headers: ["Content-Type": "application/json"], body: clipsBody)
            }
            if path.hasPrefix("/media/") {
                let name = String(path.dropFirst("/media/".count)).removingPercentEncoding ?? String(path.dropFirst("/media/".count))
                guard let data = files[name] else {
                    return HTTPReply(status: 404, body: Data("missing".utf8))
                }
                return HTTPReply(status: 200, headers: ["Content-Type": "application/octet-stream"], body: data)
            }
            return HTTPReply(status: 404, body: Data("not found".utf8))
        }
    }
}
