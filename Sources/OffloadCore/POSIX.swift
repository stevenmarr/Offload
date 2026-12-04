import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct POSIXFileInfo: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case file
        case directory
        case symlink
        case other
        case missing
    }

    public var kind: Kind
    public var size: UInt64
}

fileprivate func socketStream() -> Int32 {
    #if canImport(Darwin)
    return SOCK_STREAM
    #else
    return Int32(SOCK_STREAM.rawValue)
    #endif
}

enum POSIX {
    static func fileInfo(_ path: String) -> POSIXFileInfo {
        var info = stat()
        let rc = path.withCString { lstat($0, &info) }
        if rc != 0 {
            return POSIXFileInfo(kind: .missing, size: 0)
        }
        let mode = info.st_mode
        let kind: POSIXFileInfo.Kind
        if (mode & S_IFMT) == S_IFLNK {
            kind = .symlink
        } else if (mode & S_IFMT) == S_IFREG {
            kind = .file
        } else if (mode & S_IFMT) == S_IFDIR {
            kind = .directory
        } else {
            kind = .other
        }
        return POSIXFileInfo(kind: kind, size: UInt64(info.st_size))
    }

    static func openRead(_ path: String) throws -> Int32 {
        let fd = path.withCString { open($0, O_RDONLY) }
        if fd < 0 {
            throw OffloadError.io("Cannot read \(path): \(currentError())")
        }
        return fd
    }

    static func openWrite(_ path: String) throws -> Int32 {
        let fd = path.withCString { open($0, O_RDWR | O_CREAT, mode_t(0o644)) }
        if fd < 0 {
            throw OffloadError.io("Cannot write \(path): \(currentError())")
        }
        return fd
    }

    static func close(_ fd: Int32) {
        _ = closeFD(fd)
    }

    static func seek(_ fd: Int32, to offset: UInt64) throws {
        let result = lseek(fd, off_t(offset), SEEK_SET)
        if result < 0 {
            throw OffloadError.io("Seek failed: \(currentError())")
        }
    }

    static func read(_ fd: Int32, max: Int) throws -> Data? {
        var buffer = [UInt8](repeating: 0, count: max)
        while true {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return readFD(fd, base, max)
            }
            if n == 0 { return nil }
            if n < 0 {
                if errno == EINTR { continue }
                throw OffloadError.io("Read failed: \(currentError())")
            }
            return Data(buffer.prefix(n))
        }
    }

    static func write(_ fd: Int32, data: Data, at offset: UInt64) throws {
        if data.isEmpty { return }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = pwrite(fd, base.advanced(by: written), data.count - written, off_t(offset) + off_t(written))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw OffloadError.io("Write failed: \(currentError())")
                }
                if n == 0 {
                    throw OffloadError.io("Write made no progress")
                }
                written += n
            }
        }
    }

    static func truncate(_ fd: Int32, to size: UInt64) throws {
        if ftruncate(fd, off_t(size)) != 0 {
            throw OffloadError.io("Truncate failed: \(currentError())")
        }
    }

    static func sync(_ fd: Int32) {
        _ = fsync(fd)
    }

    static func currentError() -> String {
        String(cString: strerror(errno))
    }

    private static func closeFD(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.close(fd)
        #else
        return Glibc.close(fd)
        #endif
    }

    private static func readFD(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.read(fd, buffer, count)
        #else
        return Glibc.read(fd, buffer, count)
        #endif
    }
}

public final class TCPListener: @unchecked Sendable {
    public let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    public init(bindPort: UInt16 = 0) throws {
        let fd = socket(AF_INET, socketStream(), 0)
        if fd < 0 {
            throw OffloadError.io("socket: \(POSIX.currentError())")
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = bindPort.bigEndian
        address.sin_addr.s_addr = in_addr_t(0)
        let bindRC: Int32 = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                #if canImport(Darwin)
                return Darwin.bind(fd, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
                #else
                return Glibc.bind(fd, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
                #endif
            }
        }
        if bindRC != 0 {
            #if canImport(Darwin)
            Darwin.close(fd)
            #else
            Glibc.close(fd)
            #endif
            throw OffloadError.io("bind: \(POSIX.currentError())")
        }
        if listen(fd, 32) != 0 {
            #if canImport(Darwin)
            Darwin.close(fd)
            #else
            Glibc.close(fd)
            #endif
            throw OffloadError.io("listen: \(POSIX.currentError())")
        }
        var resolved = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRC = withUnsafeMutablePointer(to: &resolved) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                getsockname(fd, raw, &length)
            }
        }
        if nameRC != 0 {
            throw OffloadError.io("getsockname: \(POSIX.currentError())")
        }
        self.fd = fd
        self.port = UInt16(bigEndian: resolved.sin_port)
    }

    public func accept(timeout: TimeInterval) throws -> TCPConnection {
        var pollItem = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let milliseconds = Int32(timeout * 1000)
        let polled = poll(&pollItem, 1, milliseconds)
        if polled == 0 {
            throw OffloadError.io("Accept timed out")
        }
        if polled < 0 {
            throw OffloadError.io("poll: \(POSIX.currentError())")
        }
        let client = acceptFD(fd)
        if client < 0 {
            throw OffloadError.io("accept: \(POSIX.currentError())")
        }
        return TCPConnection(fd: client)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if closed { return }
        closed = true
        #if canImport(Darwin)
        Darwin.close(fd)
        #else
        Glibc.close(fd)
        #endif
    }

    private func acceptFD(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.accept(fd, nil, nil)
        #else
        return Glibc.accept(fd, nil, nil)
        #endif
    }
}

public final class TCPConnection: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    public init(fd: Int32) {
        self.fd = fd
    }

    public static func connect(host: String, port: UInt16, timeout: TimeInterval = 8) throws -> TCPConnection {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = socketStream()
        var info: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, String(port), &hints, &info)
        if rc != 0 {
            throw OffloadError.io("Cannot resolve \(host): \(String(cString: gai_strerror(rc)))")
        }
        defer { freeaddrinfo(info) }
        guard let info else {
            throw OffloadError.io("Cannot resolve \(host)")
        }
        let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        if fd < 0 {
            throw OffloadError.io("socket: \(POSIX.currentError())")
        }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let connected = connectSocket(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
        if connected != 0 && errno != EINPROGRESS {
            closeFD(fd)
            throw OffloadError.io("connect \(host):\(port): \(POSIX.currentError())")
        }
        if connected != 0 {
            var pollItem = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let polled = poll(&pollItem, 1, Int32(timeout * 1000))
            if polled <= 0 {
                closeFD(fd)
                throw OffloadError.io("Timed out connecting to \(host):\(port)")
            }
            var soError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &length)
            if soError != 0 {
                closeFD(fd)
                throw OffloadError.io("connect \(host):\(port) failed (\(soError))")
            }
        }
        _ = fcntl(fd, F_SETFL, flags)
        var time = timeval()
        time.tv_sec = 30
        time.tv_usec = 0
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        return TCPConnection(fd: fd)
    }

    public func send(_ data: Data) throws {
        signal(SIGPIPE, SIG_IGN)
        if data.isEmpty { return }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = sendFD(fd, base.advanced(by: sent), data.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw OffloadError.io("send: \(POSIX.currentError())")
                }
                if n == 0 { throw OffloadError.io("Connection closed while sending") }
                sent += n
            }
        }
    }

    public func receive(max: Int, timeout: TimeInterval) throws -> Data {
        var time = timeval()
        time.tv_sec = time_t(timeout)
        time.tv_usec = suseconds_t((timeout - Double(Int(timeout))) * 1_000_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: max)
        while true {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return recv(fd, base, max, 0)
            }
            if n == 0 { return Data() }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw OffloadError.io("Timed out waiting for data")
                }
                throw OffloadError.io("recv: \(POSIX.currentError())")
            }
            return Data(buffer.prefix(n))
        }
    }

    /// Read until the connection closes. Used for FTP data sockets and HTTP bodies.
    public func receiveUntilClose(maxChunk: Int = 64 * 1024) throws -> Data {
        var all = Data()
        while true {
            let chunk = try receive(max: maxChunk, timeout: 60)
            if chunk.isEmpty { break }
            all.append(chunk)
        }
        return all
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if closed { return }
        closed = true
        TCPConnection.closeFD(fd)
    }

    private static func connectSocket(_ fd: Int32, _ address: UnsafePointer<sockaddr>?, _ length: socklen_t) -> Int32 {
        guard let address else { return -1 }
        #if canImport(Darwin)
        return Darwin.connect(fd, address, length)
        #else
        return Glibc.connect(fd, address, length)
        #endif
    }

    private func sendFD(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.send(fd, buffer, count, 0)
        #else
        return Glibc.send(fd, buffer, count, 0)
        #endif
    }

    private static func closeFD(_ fd: Int32) {
        #if canImport(Darwin)
        _ = Darwin.close(fd)
        #else
        _ = Glibc.close(fd)
        #endif
    }
}
