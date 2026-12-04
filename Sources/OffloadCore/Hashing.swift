import Foundation

/// Checksums a DIT can hand to a client or drop into an ASC MHL.
/// xxHash64 (seed 0) is the default: fast enough for multi-gigabyte camera cards.
/// MD5 and SHA-1 stay available because some deliveries still require them.
public enum HashAlgorithm: String, Codable, Sendable, CaseIterable, Equatable {
    case xxHash64
    case md5
    case sha1

    public var mhlElement: String {
        switch self {
        case .xxHash64: return "xxh64"
        case .md5: return "md5"
        case .sha1: return "sha1"
        }
    }

    public var displayName: String {
        switch self {
        case .xxHash64: return "xxHash64"
        case .md5: return "MD5"
        case .sha1: return "SHA-1"
        }
    }
}

public protocol StreamingHasher: AnyObject {
    func update(_ data: Data)
    func finalize() -> String
}

public func makeStreamingHasher(_ algorithm: HashAlgorithm) -> StreamingHasher {
    switch algorithm {
    case .xxHash64: return XXHash64()
    case .md5: return MD5Hasher()
    case .sha1: return SHA1Hasher()
    }
}

public func hashData(_ data: Data, using algorithm: HashAlgorithm) -> String {
    let hasher = makeStreamingHasher(algorithm)
    hasher.update(data)
    return hasher.finalize()
}

public func hashFile(
    at url: URL,
    using algorithm: HashAlgorithm,
    chunkSize: Int = 1024 * 1024
) throws -> String {
    let hasher = makeStreamingHasher(algorithm)
    try updateHasher(hasher, file: url, offset: 0, count: nil, chunkSize: chunkSize)
    return hasher.finalize()
}

public func updateHasher(
    _ hasher: StreamingHasher,
    file url: URL,
    offset: UInt64,
    count: UInt64?,
    chunkSize: Int
) throws {
    let fd = try POSIX.openRead(url.path)
    defer { POSIX.close(fd) }
    if offset > 0 {
        try POSIX.seek(fd, to: offset)
    }
    var remaining = count
    while true {
        let ask: Int
        if let remaining {
            if remaining == 0 { break }
            ask = Int(min(UInt64(chunkSize), remaining))
        } else {
            ask = chunkSize
        }
        guard let chunk = try POSIX.read(fd, max: ask) else { break }
        hasher.update(chunk)
        if remaining != nil {
            remaining = remaining! - UInt64(chunk.count)
        }
    }
}

public enum Hex {
    public static func uint64(_ value: UInt64) -> String {
        var v = value
        var chars = [Character](repeating: "0", count: 16)
        let digits: [Character] = Array("0123456789abcdef")
        for i in (0..<16).reversed() {
            chars[i] = digits[Int(v & 0xF)]
            v >>= 4
        }
        return String(chars)
    }

    public static func bytes(_ bytes: [UInt8]) -> String {
        var chars: [Character] = []
        chars.reserveCapacity(bytes.count * 2)
        let digits: [Character] = Array("0123456789abcdef")
        for byte in bytes {
            chars.append(digits[Int(byte >> 4)])
            chars.append(digits[Int(byte & 0xF)])
        }
        return String(chars)
    }
}

// MARK: - xxHash64 (seed 0 unless a caller passes another seed)

public final class XXHash64: StreamingHasher {
    private static let prime1: UInt64 = 0x9E3779B185EBCA87
    private static let prime2: UInt64 = 0xC2B2AE3D27D4EB4F
    private static let prime3: UInt64 = 0x165667B19E3779F9
    private static let prime4: UInt64 = 0x85EBCA77C2B2AE63
    private static let prime5: UInt64 = 0x27D4EB2F165667C5

    private let seed: UInt64
    private var total: UInt64 = 0
    private var v1: UInt64
    private var v2: UInt64
    private var v3: UInt64
    private var v4: UInt64
    private var memory: [UInt8] = []

    public init(seed: UInt64 = 0) {
        self.seed = seed
        v1 = seed &+ Self.prime1 &+ Self.prime2
        v2 = seed &+ Self.prime2
        v3 = seed
        v4 = seed &- Self.prime1
    }

    public func update(_ data: Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 0
            let count = bytes.count
            if !memory.isEmpty {
                let need = 32 - memory.count
                if count < need {
                    memory.append(contentsOf: bytes)
                    total &+= UInt64(count)
                    return
                }
                memory.append(contentsOf: bytes.prefix(need))
                consume(memory)
                memory.removeAll(keepingCapacity: true)
                index = need
            }
            while index + 32 <= count {
                consume(Array(bytes[index..<(index + 32)]))
                index += 32
            }
            if index < count {
                memory.append(contentsOf: bytes[index..<count])
            }
            total &+= UInt64(count)
        }
    }

    public func finalize() -> String {
        var hash: UInt64
        if total >= 32 {
            hash = rotl(v1, 1) &+ rotl(v2, 7) &+ rotl(v3, 12) &+ rotl(v4, 18)
            hash = Self.merge(hash, v1)
            hash = Self.merge(hash, v2)
            hash = Self.merge(hash, v3)
            hash = Self.merge(hash, v4)
        } else {
            hash = seed &+ Self.prime5
        }
        hash &+= total
        hash = Self.finalizeRemainder(hash, memory)
        return Hex.uint64(hash)
    }

    private func consume(_ block: [UInt8]) {
        v1 = Self.round(v1, Self.load64(block, 0))
        v2 = Self.round(v2, Self.load64(block, 8))
        v3 = Self.round(v3, Self.load64(block, 16))
        v4 = Self.round(v4, Self.load64(block, 24))
    }

    private static func round(_ acc: UInt64, _ input: UInt64) -> UInt64 {
        var acc = acc &+ (input &* prime2)
        acc = rotl(acc, 31)
        return acc &* prime1
    }

    private static func merge(_ acc: UInt64, _ value: UInt64) -> UInt64 {
        let mixed = round(0, value)
        return (acc ^ mixed) &* prime1 &+ prime4
    }

    private static func finalizeRemainder(_ hash: UInt64, _ data: [UInt8]) -> UInt64 {
        var hash = hash
        var index = 0
        while data.count - index >= 8 {
            let lane = round(0, load64(data, index))
            hash ^= lane
            hash = rotl(hash, 27) &* prime1 &+ prime4
            index += 8
        }
        if data.count - index >= 4 {
            hash ^= UInt64(load32(data, index)) &* prime1
            hash = rotl(hash, 23) &* prime2 &+ prime3
            index += 4
        }
        while index < data.count {
            hash ^= UInt64(data[index]) &* prime5
            hash = rotl(hash, 11) &* prime1
            index += 1
        }
        hash ^= hash >> 33
        hash = hash &* prime2
        hash ^= hash >> 29
        hash = hash &* prime3
        hash ^= hash >> 32
        return hash
    }

    private static func load64(_ data: [UInt8], _ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[offset + i]) << (UInt64(i) * 8)
        }
        return value
    }

    private static func load32(_ data: [UInt8], _ offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(data[offset + i]) << (UInt32(i) * 8)
        }
        return value
    }
}

private func rotl(_ value: UInt64, _ shift: Int) -> UInt64 {
    (value << shift) | (value >> (64 - shift))
}

// MARK: - MD5

public final class MD5Hasher: StreamingHasher {
    private var state: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476]
    private var bitCount: UInt64 = 0
    private var buffer: [UInt8] = []

    public init() {}

    public func update(_ data: Data) {
        guard !data.isEmpty else { return }
        bitCount &+= UInt64(data.count) &* 8
        buffer.append(contentsOf: data)
        while buffer.count >= 64 {
            compress(Array(buffer.prefix(64)))
            buffer.removeFirst(64)
        }
    }

    public func finalize() -> String {
        var tail = buffer
        tail.append(0x80)
        while tail.count % 64 != 56 {
            tail.append(0)
        }
        var length = bitCount.littleEndian
        withUnsafeBytes(of: &length) { tail.append(contentsOf: $0) }
        var index = 0
        while index < tail.count {
            compress(Array(tail[index..<(index + 64)]))
            index += 64
        }
        var out: [UInt8] = []
        out.reserveCapacity(16)
        for word in state {
            var le = word.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        return Hex.bytes(out)
    }

    private func compress(_ block: [UInt8]) {
        var words = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            let o = i * 4
            words[i] = UInt32(block[o])
                | (UInt32(block[o + 1]) << 8)
                | (UInt32(block[o + 2]) << 16)
                | (UInt32(block[o + 3]) << 24)
        }
        var a = state[0], b = state[1], c = state[2], d = state[3]
        for i in 0..<64 {
            let f: UInt32
            let g: Int
            if i < 16 {
                f = (b & c) | ((~b) & d)
                g = i
            } else if i < 32 {
                f = (d & b) | ((~d) & c)
                g = (5 * i + 1) % 16
            } else if i < 48 {
                f = b ^ c ^ d
                g = (3 * i + 5) % 16
            } else {
                f = c ^ (b | (~d))
                g = (7 * i) % 16
            }
            let sum = a &+ f &+ Self.k[i] &+ words[g]
            a = d
            d = c
            c = b
            b = b &+ rotl32(sum, Int(Self.shifts[i]))
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
    }

    private static let shifts: [UInt32] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    ]

    private static let k: [UInt32] = [
        0xD76AA478, 0xE8C7B756, 0x242070DB, 0xC1BDCEEE, 0xF57C0FAF, 0x4787C62A, 0xA8304613, 0xFD469501,
        0x698098D8, 0x8B44F7AF, 0xFFFF5BB1, 0x895CD7BE, 0x6B901122, 0xFD987193, 0xA679438E, 0x49B40821,
        0xF61E2562, 0xC040B340, 0x265E5A51, 0xE9B6C7AA, 0xD62F105D, 0x02441453, 0xD8A1E681, 0xE7D3FBC8,
        0x21E1CDE6, 0xC33707D6, 0xF4D50D87, 0x455A14ED, 0xA9E3E905, 0xFCEFA3F8, 0x676F02D9, 0x8D2A4C8A,
        0xFFFA3942, 0x8771F681, 0x6D9D6122, 0xFDE5380C, 0xA4BEEA44, 0x4BDECFA9, 0xF6BB4B60, 0xBEBFBC70,
        0x289B7EC6, 0xEAA127FA, 0xD4EF3085, 0x04881D05, 0xD9D4D039, 0xE6DB99E5, 0x1FA27CF8, 0xC4AC5665,
        0xF4292244, 0x432AFF97, 0xAB9423A7, 0xFC93A039, 0x655B59C3, 0x8F0CCC92, 0xFFEFF47D, 0x85845DD1,
        0x6FA87E4F, 0xFE2CE6E0, 0xA3014314, 0x4E0811A1, 0xF7537E82, 0xBD3AF235, 0x2AD7D2BB, 0xEB86D391
    ]
}

private func rotl32(_ value: UInt32, _ shift: Int) -> UInt32 {
    (value << shift) | (value >> (32 - shift))
}

// MARK: - SHA-1

public final class SHA1Hasher: StreamingHasher {
    private var state: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
    private var bitCount: UInt64 = 0
    private var buffer: [UInt8] = []

    public init() {}

    public func update(_ data: Data) {
        guard !data.isEmpty else { return }
        bitCount &+= UInt64(data.count) &* 8
        buffer.append(contentsOf: data)
        while buffer.count >= 64 {
            compress(Array(buffer.prefix(64)))
            buffer.removeFirst(64)
        }
    }

    public func finalize() -> String {
        var tail = buffer
        tail.append(0x80)
        while tail.count % 64 != 56 {
            tail.append(0)
        }
        var length = bitCount.bigEndian
        withUnsafeBytes(of: &length) { tail.append(contentsOf: $0) }
        var index = 0
        while index < tail.count {
            compress(Array(tail[index..<(index + 64)]))
            index += 64
        }
        var out: [UInt8] = []
        out.reserveCapacity(20)
        for word in state {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        return Hex.bytes(out)
    }

    private func compress(_ block: [UInt8]) {
        var words = [UInt32](repeating: 0, count: 80)
        for i in 0..<16 {
            let o = i * 4
            words[i] = (UInt32(block[o]) << 24)
                | (UInt32(block[o + 1]) << 16)
                | (UInt32(block[o + 2]) << 8)
                | UInt32(block[o + 3])
        }
        for i in 16..<80 {
            words[i] = rotl32(words[i - 3] ^ words[i - 8] ^ words[i - 14] ^ words[i - 16], 1)
        }
        var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4]
        for i in 0..<80 {
            let f: UInt32
            let k: UInt32
            if i < 20 {
                f = (b & c) | ((~b) & d)
                k = 0x5A827999
            } else if i < 40 {
                f = b ^ c ^ d
                k = 0x6ED9EBA1
            } else if i < 60 {
                f = (b & c) | (b & d) | (c & d)
                k = 0x8F1BBCDC
            } else {
                f = b ^ c ^ d
                k = 0xCA62C1D6
            }
            let temp = rotl32(a, 5) &+ f &+ e &+ k &+ words[i]
            e = d
            d = c
            c = rotl32(b, 30)
            b = a
            a = temp
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
    }
}
