import XCTest
@testable import OffloadCore

final class HashTests: XCTestCase {
    func testKnownVectors() {
        let samples: [(String, String, String, String)] = [
            ("", "ef46db3751d8e999", "d41d8cd98f00b204e9800998ecf8427e", "da39a3ee5e6b4b0d3255bfef95601890afd80709"),
            ("a", "d24ec4f1a98c6e5b", "0cc175b9c0f1b6a831c399e269772661", "86f7e437faa5a7fce15d1ddcb9eaeaea377667b8"),
            ("abc", "44bc2cf5ad770999", "900150983cd24fb0d6963f7d28e17f72", "a9993e364706816aba3e25717850c26c9cd0d89d"),
            ("message digest", "066ed728fceeb3be", "f96b697d7cb7938d525a2f31aaf161d0", "c12252ceda8be8994d5fa0290a47231c1d16aae3"),
            ("hello world", "45ab6734b21e6968", "5eb63bbbe01eeed093cb22bb8f5acdc3", "2aae6c35c94fcfb415dbe95f408b9ce91ee846ed")
        ]
        for sample in samples {
            let data = Data(sample.0.utf8)
            XCTAssertEqual(hashData(data, using: .xxHash64), sample.1, sample.0)
            XCTAssertEqual(hashData(data, using: .md5), sample.2, sample.0)
            XCTAssertEqual(hashData(data, using: .sha1), sample.3, sample.0)
        }
    }

    func testStreamingMatchesOneShot() {
        var bytes = Data()
        for _ in 0..<3 { bytes.append(contentsOf: (0..<256).map(UInt8.init)) }
        bytes.append(contentsOf: Array("tail".utf8))
        XCTAssertEqual(bytes.count, 772)
        XCTAssertEqual(hashData(bytes, using: .xxHash64), "2a74de530bdf2a9f")
        XCTAssertEqual(hashData(bytes, using: .md5), "2c898087a82b8cb34b71f0aceb08649b")
        XCTAssertEqual(hashData(bytes, using: .sha1), "2203a246c49632812bd51e50dbe6b27f9fee8ea7")

        for algorithm in HashAlgorithm.allCases {
            let whole = hashData(bytes, using: algorithm)
            let hasher = makeStreamingHasher(algorithm)
            var index = 0
            while index < bytes.count {
                let end = min(index + 7, bytes.count)
                hasher.update(bytes.subdata(in: index..<end))
                index = end
            }
            XCTAssertEqual(hasher.finalize(), whole, algorithm.rawValue)
        }
    }

    func testXXHashSeed() {
        let hasher = XXHash64(seed: 7)
        hasher.update(Data("abc".utf8))
        XCTAssertEqual(hasher.finalize(), "9e755206156676d7")
    }

    func testFileHashMatchesData() throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let url = dir.url.appendingPathComponent("clip.bin")
        let data = Data(repeating: 0x5A, count: 50_000)
        try data.write(to: url)
        XCTAssertEqual(try hashFile(at: url, using: .xxHash64, chunkSize: 1000), hashData(data, using: .xxHash64))
    }
}

final class CopyVerifyTests: XCTestCase {
    func testPreservesFoldersAndVerifiesEveryDestination() async throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let source = try dir.folder("card")
        let master = try dir.folder("master")
        let backup = try dir.folder("backup")
        let clip = Data("camera-original".utf8)
        try dir.write(clip, "card/A001/clip.mov")
        try dir.write(Data("audio".utf8), "card/A001/audio.wav")
        try Data().write(to: source.appendingPathComponent(".DS_Store"))
        let link = source.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source.appendingPathComponent("A001/clip.mov"))

        let destinations = [
            CopyDestination(name: "Master", role: .master, path: master.path),
            CopyDestination(name: "Backup", role: .backup, path: backup.path)
        ]
        let summary = try await VerifiedCopy.run(VerifiedCopyRequest(
            sourceRoot: source,
            destinations: destinations,
            algorithm: .xxHash64,
            journalURL: dir.url.appendingPathComponent("journal.json"),
            chunkSize: 4
        ))
        XCTAssertTrue(summary.allVerified)
        XCTAssertEqual(summary.journal.files.map(\.relativePath), ["A001/audio.wav", "A001/clip.mov"])
        for root in [master, backup] {
            let copied = try Data(contentsOf: root.appendingPathComponent("A001/clip.mov"))
            XCTAssertEqual(copied, clip)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".DS_Store").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("linked").path))
        }
        let expected = hashData(clip, using: .xxHash64)
        for file in summary.journal.files where file.relativePath.hasSuffix("clip.mov") {
            XCTAssertEqual(file.sourceHash, expected)
            XCTAssertEqual(file.destinations.map(\.hash), [expected, expected])
        }
        let again = try await VerifiedCopy.run(VerifiedCopyRequest(
            sourceRoot: source,
            destinations: destinations,
            algorithm: .xxHash64,
            journalURL: dir.url.appendingPathComponent("journal.json"),
            chunkSize: 4
        ))
        XCTAssertEqual(again.bytesWrittenThisRun, 0)
    }

    func testMismatchIsRetriedThenVerified() async throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let source = try dir.folder("card")
        let master = try dir.folder("master")
        let flaky = try dir.folder("backup")
        try dir.write(Data(repeating: 0x11, count: 80), "card/take.mov")
        let flakyID = UUID()
        let summary = try await VerifiedCopy.run(VerifiedCopyRequest(
            sourceRoot: source,
            destinations: [
                CopyDestination(name: "Master", role: .master, path: master.path),
                CopyDestination(id: flakyID, name: "Backup", role: .backup, path: flaky.path)
            ],
            algorithm: .md5,
            journalURL: dir.url.appendingPathComponent("journal.json"),
            chunkSize: 16,
            maxAttempts: 3,
            chunkTransform: { id, attempt, data in
                guard id == flakyID, attempt == 1, var bytes = [UInt8](data).first else { return data }
                bytes ^= 0xFF
                var copy = data
                copy[0] = bytes
                return copy
            }
        ))
        XCTAssertTrue(summary.allVerified)
        let backup = try Data(contentsOf: flaky.appendingPathComponent("take.mov"))
        XCTAssertEqual(backup, Data(repeating: 0x11, count: 80))
        let record = try XCTUnwrap(summary.journal.files.first?.destinations.first { $0.id == flakyID })
        XCTAssertEqual(record.attempts, 1)
        XCTAssertEqual(record.state, .verified)
    }

    func testFailedDriveDoesNotStopTheOther() async throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let source = try dir.folder("card")
        let master = try dir.folder("master")
        try dir.write(Data("ok".utf8), "card/a.mov")
        let blocked = dir.url.appendingPathComponent("not-a-folder")
        try Data("file".utf8).write(to: blocked)
        let summary = try await VerifiedCopy.run(VerifiedCopyRequest(
            sourceRoot: source,
            destinations: [
                CopyDestination(name: "Master", role: .master, path: master.path),
                CopyDestination(name: "Backup", role: .backup, path: blocked.path)
            ],
            algorithm: .sha1,
            journalURL: dir.url.appendingPathComponent("journal.json"),
            chunkSize: 8,
            maxAttempts: 1
        ))
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("a.mov")), Data("ok".utf8))
        let states = try XCTUnwrap(summary.journal.files.first?.destinations.map(\.state))
        XCTAssertEqual(states, [.verified, .failed])
    }

    func testResumeAfterInterruption() async throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let source = try dir.folder("card")
        let master = try dir.folder("master")
        let payload = Data((0..<300).map { UInt8($0 % 251) })
        try dir.write(payload, "card/long.mxf")
        let journal = dir.url.appendingPathComponent("journal.json")
        let destination = CopyDestination(name: "Master", role: .master, path: master.path)
        do {
            _ = try await VerifiedCopy.run(VerifiedCopyRequest(
                sourceRoot: source,
                destinations: [destination],
                journalURL: journal,
                chunkSize: 40,
                maxBytesThisRun: 100
            ))
            XCTFail("Expected an interruption")
        } catch OffloadError.interrupted {
        }
        let partial = master.appendingPathComponent("long.mxf.offload-partial")
        let partialSize = POSIX.fileInfo(partial.path).size
        XCTAssertGreaterThan(partialSize, 0)
        XCTAssertLessThan(partialSize, UInt64(payload.count))
        let summary = try await VerifiedCopy.run(VerifiedCopyRequest(
            sourceRoot: source,
            destinations: [destination],
            journalURL: journal,
            chunkSize: 40
        ))
        XCTAssertTrue(summary.allVerified)
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("long.mxf")), payload)
        XCTAssertEqual(summary.journal.files.first?.sourceHash, hashData(payload, using: .xxHash64))
        XCTAssertEqual(POSIX.fileInfo(partial.path).kind, .missing)
    }
}

final class TestFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("offload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: url) }
    func folder(_ name: String) throws -> URL {
        let folder = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    func write(_ data: Data, _ relative: String) throws {
        let file = childURL(url, relativePath: relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}
