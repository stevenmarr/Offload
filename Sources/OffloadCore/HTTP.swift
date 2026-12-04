import Foundation

public struct HTTPReply: Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    public var path: String
    public var headers: [String: String]

    public init(method: String, path: String, headers: [String: String]) {
        self.method = method
        self.path = path
        self.headers = headers
    }
}

public enum HTTPClient {
    public static func get(host: String, port: UInt16, path: String, headers: [String: String] = [:], timeout: TimeInterval = 8) throws -> HTTPReply {
        let connection = try TCPConnection.connect(host: host, port: port, timeout: timeout)
        defer { connection.close() }
        try send(connection, method: "GET", host: host, port: port, path: path, headers: headers)
        let (status, responseHeaders, rest) = try readHead(connection, timeout: timeout)
        let body = try readBody(connection, headers: responseHeaders, already: rest, timeout: timeout)
        return HTTPReply(status: status, headers: responseHeaders, body: body)
    }

    public static func contentLength(host: String, port: UInt16, path: String, timeout: TimeInterval = 8) throws -> UInt64 {
        let connection = try TCPConnection.connect(host: host, port: port, timeout: timeout)
        defer { connection.close() }
        try send(connection, method: "GET", host: host, port: port, path: path, headers: ["Range": "bytes=0-0"])
        let (status, headers, _) = try readHead(connection, timeout: timeout)
        guard status == 200 || status == 206 else {
            throw OffloadError.http(status, path)
        }
        if let range = headers["content-range"], let total = range.split(separator: "/").last, let bytes = UInt64(total) {
            return bytes
        }
        if let length = headers["content-length"], let bytes = UInt64(length), status == 200 {
            return bytes
        }
        throw OffloadError.http(status, "No length for \(path)")
    }

    public static func download(
        host: String,
        port: UInt16,
        path: String,
        to url: URL,
        offset: UInt64,
        timeout: TimeInterval = 30,
        onChunk: ((Data) -> Void)? = nil
    ) throws {
        let connection = try TCPConnection.connect(host: host, port: port, timeout: timeout)
        defer { connection.close() }
        var headers: [String: String] = [:]
        if offset > 0 { headers["Range"] = "bytes=\(offset)-" }
        try send(connection, method: "GET", host: host, port: port, path: path, headers: headers)
        let (status, responseHeaders, rest) = try readHead(connection, timeout: timeout)
        guard status == 200 || status == 206 else { throw OffloadError.http(status, path) }
        let writeOffset = status == 206 ? offset : 0
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = try POSIX.openWrite(url.path)
        defer { POSIX.close(fd) }
        if writeOffset == 0 { try POSIX.truncate(fd, to: 0) }
        var cursor = writeOffset
        if !rest.isEmpty {
            try POSIX.write(fd, data: rest, at: cursor)
            cursor += UInt64(rest.count)
            onChunk?(rest)
        }
        if let length = responseHeaders["content-length"].flatMap(UInt64.init) {
            var remaining = length - UInt64(rest.count)
            while remaining > 0 {
                let chunk = try connection.receive(max: Int(min(remaining, 64 * 1024)), timeout: timeout)
                if chunk.isEmpty { throw OffloadError.http(status, "Body ended early") }
                try POSIX.write(fd, data: chunk, at: cursor)
                cursor += UInt64(chunk.count)
                remaining -= UInt64(chunk.count)
                onChunk?(chunk)
            }
        } else {
            while true {
                let chunk = try connection.receive(max: 64 * 1024, timeout: timeout)
                if chunk.isEmpty { break }
                try POSIX.write(fd, data: chunk, at: cursor)
                cursor += UInt64(chunk.count)
                onChunk?(chunk)
            }
        }
        POSIX.sync(fd)
    }

    private static func send(_ connection: TCPConnection, method: String, host: String, port: UInt16, path: String, headers: [String: String]) throws {
        var request = "\(method) \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\nUser-Agent: Offload/\(OffloadVersion.current)\r\n"
        for (key, value) in headers {
            request += "\(key): \(value)\r\n"
        }
        request += "\r\n"
        try connection.send(Data(request.utf8))
    }

    private static func readHead(_ connection: TCPConnection, timeout: TimeInterval) throws -> (Int, [String: String], Data) {
        var buffer = Data()
        while buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
            let chunk = try connection.receive(max: 8192, timeout: timeout)
            if chunk.isEmpty { throw OffloadError.http(0, "Connection closed before headers") }
            buffer.append(chunk)
            if buffer.count > 1024 * 1024 { throw OffloadError.http(0, "Headers too large") }
        }
        guard let marker = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            throw OffloadError.http(0, "No header terminator")
        }
        let head = String(decoding: buffer[..<marker.lowerBound], as: UTF8.self)
        let rest = buffer[marker.upperBound...]
        let lines = head.split(separator: "\r\n", omittingEmptySubsequences: false).map(String.init)
        guard let statusLine = lines.first else { throw OffloadError.http(0, "Empty status") }
        let pieces = statusLine.split(separator: " ")
        guard pieces.count >= 2, let status = Int(pieces[1]) else { throw OffloadError.http(0, statusLine) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where line.contains(":") {
            let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
            headers[parts[0].trimmingCharacters(in: .whitespaces).lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers, Data(rest))
    }

    private static func readBody(_ connection: TCPConnection, headers: [String: String], already: Data, timeout: TimeInterval) throws -> Data {
        if let lengthText = headers["content-length"], let length = Int(lengthText) {
            var body = already
            while body.count < length {
                let chunk = try connection.receive(max: length - body.count, timeout: timeout)
                if chunk.isEmpty { break }
                body.append(chunk)
            }
            if body.count > length { body = body.prefix(length) }
            return body
        }
        var body = already
        while true {
            let chunk = try connection.receive(max: 64 * 1024, timeout: timeout)
            if chunk.isEmpty { break }
            body.append(chunk)
        }
        return body
    }
}

public final class MockHTTPServer: @unchecked Sendable {
    public let port: UInt16
    private let listener: TCPListener
    private let lock = NSLock()
    private var stopped = false
    private var recorded: [HTTPRequest] = []
    private let handler: @Sendable (HTTPRequest) -> HTTPReply
    private let queue = DispatchQueue(label: "offload.mock.http")

    public init(handler: @escaping @Sendable (HTTPRequest) -> HTTPReply) throws {
        self.handler = handler
        listener = try TCPListener(bindPort: 0)
        port = listener.port
        queue.async { [weak self] in self?.serve() }
    }

    public func stop() {
        lock.lock(); stopped = true; lock.unlock()
        listener.close()
    }

    public func requests() -> [HTTPRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    private func serve() {
        while !isStopped {
            do {
                let connection = try listener.accept(timeout: 0.3)
                respond(connection)
            } catch { continue }
        }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func respond(_ connection: TCPConnection) {
        defer { connection.close() }
        do {
            let (request, _) = try readRequest(connection)
            lock.lock()
            recorded.append(request)
            lock.unlock()
            let reply = handler(request)
            var head = "HTTP/1.1 \(reply.status) OK\r\nConnection: close\r\nContent-Length: \(reply.body.count)\r\n"
            for (key, value) in reply.headers where key.lowercased() != "content-length" {
                head += "\(key): \(value)\r\n"
            }
            head += "\r\n"
            try connection.send(Data(head.utf8) + reply.body)
        } catch {
            return
        }
    }

    private func readRequest(_ connection: TCPConnection) throws -> (HTTPRequest, Data) {
        var buffer = Data()
        while buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
            let chunk = try connection.receive(max: 8192, timeout: 5)
            if chunk.isEmpty { throw OffloadError.http(0, "closed") }
            buffer.append(chunk)
        }
        guard let marker = buffer.range(of: Data("\r\n\r\n".utf8)) else { throw OffloadError.http(0, "headers") }
        let head = String(decoding: buffer[..<marker.lowerBound], as: UTF8.self)
        let lines = head.split(separator: "\r\n").map(String.init)
        let parts = (lines.first ?? "").split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where line.contains(":") {
            let pair = line.split(separator: ":", maxSplits: 1).map(String.init)
            headers[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        return (HTTPRequest(method: String(parts.first ?? "GET"), path: String(parts.dropFirst().first ?? "/"), headers: headers), Data())
    }
}
