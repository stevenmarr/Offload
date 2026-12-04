import Foundation

public final class FTPClient: @unchecked Sendable {
    private let connection: TCPConnection
    private var buffer = Data()

    public init(connection: TCPConnection) {
        self.connection = connection
    }

    public static func connect(host: String, port: UInt16, username: String, password: String, timeout: TimeInterval = 8) throws -> FTPClient {
        let connection = try TCPConnection.connect(host: host, port: port, timeout: timeout)
        let client = FTPClient(connection: connection)
        let banner = try client.readResponse(timeout: timeout)
        guard banner.code == 220 else { throw OffloadError.ftp("Unexpected banner \(banner.code)") }
        try client.expect(client.command("USER \(username)"), codes: [230, 331])
        if client.lastAllowsPassword {
            try client.expect(client.command("PASS \(password)"), codes: [230])
        }
        try client.expect(client.command("TYPE I"), codes: [200])
        return client
    }

    private var lastAllowsPassword = true

    public func close() {
        try? connection.send(Data("QUIT\r\n".utf8))
        connection.close()
    }

    public func size(of path: String) throws -> UInt64 {
        let response = try command("SIZE \(path)")
        guard response.code == 213, let bytes = UInt64(response.text.split(separator: " ").last.map(String.init) ?? "") else {
            throw OffloadError.ftp("SIZE \(path) failed: \(response.code) \(response.text)")
        }
        return bytes
    }

    public func download(path: String, to url: URL, offset: UInt64 = 0, onChunk: ((Data) -> Void)? = nil) throws {
        let (host, port) = try passive()
        let data = try TCPConnection.connect(host: host, port: port, timeout: 10)
        defer { data.close() }
        if offset > 0 {
            try expect(command("REST \(offset)"), codes: [350])
        }
        let opened = try command("RETR \(path)")
        guard opened.code == 150 || opened.code == 125 else {
            throw OffloadError.ftp("RETR \(path) failed: \(opened.code) \(opened.text)")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = try POSIX.openWrite(url.path)
        defer { POSIX.close(fd) }
        if offset == 0 {
            try POSIX.truncate(fd, to: 0)
        }
        var cursor = offset
        while true {
            let chunk = try data.receive(max: 64 * 1024, timeout: 60)
            if chunk.isEmpty { break }
            try POSIX.write(fd, data: chunk, at: cursor)
            cursor += UInt64(chunk.count)
            onChunk?(chunk)
        }
        POSIX.sync(fd)
        let done = try readResponse(timeout: 30)
        guard done.code == 226 || done.code == 250 else {
            throw OffloadError.ftp("Transfer failed: \(done.code) \(done.text)")
        }
    }

    private func passive() throws -> (String, UInt16) {
        let response = try command("PASV")
        guard response.code == 227 else { throw OffloadError.ftp("PASV failed: \(response.text)") }
        guard let open = response.text.lastIndex(of: "("), let close = response.text.lastIndex(of: ")"), open < close else {
            throw OffloadError.ftp("Cannot read PASV reply \(response.text)")
        }
        let parts = response.text[response.text.index(after: open)..<close].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count == 6, let p1 = Int(parts[4]), let p2 = Int(parts[5]) else {
            throw OffloadError.ftp("Cannot read PASV reply \(response.text)")
        }
        return (parts[0...3].joined(separator: "."), UInt16(p1 * 256 + p2))
    }

    private func command(_ line: String) throws -> FTPResponse {
        try connection.send(Data((line + "\r\n").utf8))
        return try readResponse(timeout: 20)
    }

    private func expect(_ response: FTPResponse, codes: [Int]) throws {
        if !codes.contains(response.code) {
            throw OffloadError.ftp("\(response.code) \(response.text)")
        }
        lastAllowsPassword = response.code == 331
    }

    private func readResponse(timeout: TimeInterval) throws -> FTPResponse {
        var lines: [String] = []
        while true {
            let line = try readLine(timeout: timeout)
            lines.append(line)
            if line.count >= 4, let code = Int(line.prefix(3)), line.dropFirst(3).first == " " {
                let text = lines.joined(separator: " ")
                let tail = line.dropFirst(4)
                return FTPResponse(code: code, text: String(tail).isEmpty ? text : String(tail))
            }
            if lines.count > 40 { throw OffloadError.ftp("Runaway FTP reply") }
        }
    }

    private func readLine(timeout: TimeInterval) throws -> String {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                var end = newline
                var lineEnd = newline
                if newline > buffer.startIndex && buffer[buffer.index(before: newline)] == 0x0D {
                    lineEnd = buffer.index(before: newline)
                }
                let line = String(decoding: buffer[buffer.startIndex..<lineEnd], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex..<buffer.index(after: end))
                return line
            }
            let chunk = try connection.receive(max: 4096, timeout: timeout)
            if chunk.isEmpty { throw OffloadError.ftp("Connection closed") }
            buffer.append(chunk)
        }
    }
}

private struct FTPResponse {
    var code: Int
    var text: String
}

public final class MockFTPServer: @unchecked Sendable {
    public let port: UInt16
    private let listener: TCPListener
    private let lock = NSLock()
    private var stopped = false
    private var files: [String: Data] = [:]
    private var growing: Set<String> = []
    private var growth: Int = 64
    private var log: [String] = []
    private let queue = DispatchQueue(label: "offload.mock.ftp")

    public init() throws {
        listener = try TCPListener(bindPort: 0)
        port = listener.port
        queue.async { [weak self] in self?.serve() }
    }

    public func stop() {
        lock.lock(); stopped = true; lock.unlock()
        listener.close()
    }

    public func setFile(path: String, data: Data) {
        lock.lock(); files[normalize(path)] = data; lock.unlock()
    }

    public func setGrowing(path: String, by amount: Int = 64) {
        lock.lock()
        growing.insert(normalize(path))
        growth = amount
        lock.unlock()
    }

    public func requests() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    private func serve() {
        while !isStopped {
            do {
                let connection = try listener.accept(timeout: 0.3)
                session(connection)
            } catch { continue }
        }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func session(_ connection: TCPConnection) {
        var buffer = Data()
        var rest: UInt64 = 0
        var passive: TCPListener?
        defer { passive?.close() }
        do {
            try connection.send(Data("220 Offload mock FTP\r\n".utf8))
            while !isStopped {
                let chunk = try connection.receive(max: 4096, timeout: 30)
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let line = popLine(&buffer) {
                    let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { continue }
                    let pieces = text.split(separator: " ", maxSplits: 1).map(String.init)
                    let verb = pieces[0].uppercased()
                    let argument = pieces.count > 1 ? pieces[1] : ""
                    switch verb {
                    case "USER":
                        try connection.send(Data("331 Password required\r\n".utf8))
                    case "PASS":
                        try connection.send(Data("230 Logged in\r\n".utf8))
                    case "TYPE", "NOOP", "SYST", "CWD", "PWD":
                        let reply = verb == "PWD" ? "257 \"/\"\r\n" : (verb == "SYST" ? "215 UNIX Type: L8\r\n" : "200 ok\r\n")
                        try connection.send(Data(reply.utf8))
                    case "SIZE":
                        note("SIZE \(normalize(argument))")
                        if var data = file(normalize(argument)) {
                            if isGrowing(normalize(argument)) {
                                data.append(Data(repeating: 0xAB, count: growth))
                                store(normalize(argument), data)
                            }
                            try connection.send(Data("213 \(data.count)\r\n".utf8))
                        } else {
                            try connection.send(Data("550 Missing\r\n".utf8))
                        }
                    case "PASV":
                        passive?.close()
                        let listener = try TCPListener(bindPort: 0)
                        passive = listener
                        try connection.send(Data("227 Entering Passive Mode (\(pasv(port: listener.port)))\r\n".utf8))
                    case "REST":
                        rest = UInt64(argument) ?? 0
                        try connection.send(Data("350 Restarting\r\n".utf8))
                    case "RETR":
                        let path = normalize(argument)
                        note("RETR \(path)")
                        guard var data = file(path) else {
                            try connection.send(Data("550 Missing\r\n".utf8))
                            continue
                        }
                        guard let listener = passive else {
                            try connection.send(Data("425 Use PASV first\r\n".utf8))
                            continue
                        }
                        let start = Int(min(UInt64(data.count), rest))
                        rest = 0
                        if start > 0 { data = data.subdata(in: start..<data.count) }
                        let dataConnection = try listener.accept(timeout: 5)
                        try connection.send(Data("150 Opening binary\r\n".utf8))
                        try dataConnection.send(data)
                        dataConnection.close()
                        listener.close()
                        passive = nil
                        try connection.send(Data("226 Transfer complete\r\n".utf8))
                    case "QUIT":
                        try connection.send(Data("221 Bye\r\n".utf8))
                        connection.close()
                        return
                    default:
                        try connection.send(Data("502 Unsupported\r\n".utf8))
                    }
                }
            }
        } catch {
            connection.close()
        }
    }

    private func pasv(port: UInt16) -> String {
        let high = Int(port) / 256
        let low = Int(port) % 256
        return "127,0,0,1,\(high),\(low)"
    }

    private func normalize(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func file(_ path: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return files[path]
    }

    private func store(_ path: String, _ data: Data) {
        lock.lock(); files[path] = data; lock.unlock()
    }

    private func isGrowing(_ path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return growing.contains(path)
    }

    private func note(_ line: String) {
        lock.lock(); log.append(line); lock.unlock()
    }

    private func popLine(_ buffer: inout Data) -> String? {
        guard let newline = buffer.firstIndex(of: 0x0A) else { return nil }
        var lineEnd = newline
        if newline > buffer.startIndex && buffer[buffer.index(before: newline)] == 0x0D {
            lineEnd = buffer.index(before: newline)
        }
        let line = String(decoding: buffer[buffer.startIndex..<lineEnd], as: UTF8.self)
        buffer.removeSubrange(buffer.startIndex..<buffer.index(after: newline))
        return line
    }
}
