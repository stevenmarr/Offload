import XCTest
@testable import OffloadCore

final class RecordStateTests: XCTestCase {
    func testRecordingClipIsNeverClosed() {
        let detector = RecordStateDetector()
        let open = RemoteClip(id: "2", name: "A_CAM_0002.mov", remotePath: "A_CAM_0002.mov", isRecording: true)
        let done = RemoteClip(id: "1", name: "A_CAM_0001.mov", remotePath: "A_CAM_0001.mov")
        let recording = RemoteDeckState(phase: .recording, activeClipPath: "A_CAM_0002.mov", clips: [done, open])
        XCTAssertEqual(detector.closedClips(in: recording).map(\.name), ["A_CAM_0001.mov"])
        XCTAssertEqual(detector.recordingClips(in: recording).map(\.name), ["A_CAM_0002.mov"])

        let stopped = RemoteDeckState(phase: .stopped, activeClipPath: nil, clips: [
            done,
            RemoteClip(id: "2", name: "A_CAM_0002.mov", remotePath: "A_CAM_0002.mov")
        ])
        XCTAssertEqual(detector.closedClips(in: stopped).map(\.name), ["A_CAM_0001.mov", "A_CAM_0002.mov"])
    }

    func testActiveClipIsClosedWhenRecordStopsEvenWithoutFlag() {
        var detector = RecordStateDetector()
        let clip = RemoteClip(id: "7", name: "B CAM 0007.mov", remotePath: "B CAM 0007.mov")
        let live = RemoteDeckState(phase: .recording, activeClipPath: "B CAM 0007.mov", clips: [clip])
        XCTAssertTrue(detector.closedClips(in: live).isEmpty)
        let idle = RemoteDeckState(phase: .preview, clips: [clip])
        XCTAssertEqual(detector.closedClips(in: idle).map(\.id), ["7"])
        detector.markTransferred(path: clip.remotePath, bytes: 10)
        XCTAssertTrue(detector.isTransferred(path: clip.remotePath, bytes: 10))
        XCTAssertFalse(detector.isTransferred(path: clip.remotePath, bytes: 11))
    }

    func testHyperDeckParserReadsRecordAndClipNamesWithSpaces() {
        let transcript = """
        500 connection info:
        protocol version: 1.11
        model: HyperDeck Studio HD Mini

        208 transport info:
        status: record
        speed: 0
        slot id: 1
        clip id: 2
        display timecode: 01:00:05:12
        timecode: 01:00:05:12
        video format: 1080p59.94
        loop: false

        205 clips info:
        clip count: 2
        1: 01:00:00:00 00:00:10:00 01:00:00:00 01:00:10:00 A_CAM_0001.mov
        2: 01:00:10:00 00:00:03:12 01:00:10:00 01:00:13:12 Guest Cam 0002.mov

        """
        let messages = HyperDeckParser.messages(in: transcript)
        XCTAssertEqual(messages.map(\.code), [500, 208, 205])
        let transport = HyperDeckParser.transport(from: messages[1])
        XCTAssertEqual(transport.phase, .recording)
        XCTAssertEqual(transport.clipID, "2")
        let clips = HyperDeckParser.clips(from: messages[2])
        XCTAssertEqual(clips.map(\.name), ["A_CAM_0001.mov", "Guest Cam 0002.mov"])
        let state = HyperDeckParser.remoteState(transport: transport, clips: clips, model: "HyperDeck Studio HD Mini")
        XCTAssertEqual(state.activeClipPath, "Guest Cam 0002.mov")
        XCTAssertEqual(RecordStateDetector().closedClips(in: state).map(\.name), ["A_CAM_0001.mov"])
    }

    func testVersionOneClipLine() {
        let clip = HyperDeckParser.parseClipLine("3: Interview A 01:02:03:04 00:10:00:00")
        XCTAssertEqual(clip?.name, "Interview A")
        XCTAssertEqual(clip?.durationTimecode, "00:10:00:00")
    }
}

final class DeckPullTests: XCTestCase {
    func testHyperDeckDownloadsClosedClipsOnlyAndSkipsThemNextTime() async throws {
        let deck = try MockHyperDeck()
        let ftp = try MockFTPServer()
        defer { deck.stop(); ftp.stop() }
        deck.setClips([
            HyperDeckClip(id: 1, name: "A_CAM_0001.mov", startTimecode: "01:00:00:00", durationTimecode: "00:00:10:00"),
            HyperDeckClip(id: 2, name: "A_CAM_0002.mov", startTimecode: "01:00:10:00", durationTimecode: "00:00:01:00")
        ])
        deck.setTransport(status: "record", clipID: 2, timecode: "01:00:10:12", format: "1080p25")
        let closed = Data("closed-clip".utf8)
        let open = Data("still-recording".utf8)
        ftp.setFile(path: "A_CAM_0001.mov", data: closed)
        ftp.setFile(path: "A_CAM_0002.mov", data: open)

        let dir = try TestFolder()
        defer { dir.remove() }
        let master = try dir.folder("master")
        let backup = try dir.folder("backup")
        let endpoint = DeckEndpoint(kind: .hyperDeck, name: "HyperDeck A", host: "127.0.0.1", controlPort: deck.port, ftpPort: ftp.port)
        let destinations = [
            CopyDestination(name: "Master", role: .master, path: master.path),
            CopyDestination(name: "Backup", role: .backup, path: backup.path)
        ]
        let first = try await DeckPull.pullOnce(endpoint: endpoint, destinations: destinations, directory: dir.url.appendingPathComponent("pull"))
        XCTAssertEqual(first.downloaded, ["A_CAM_0001.mov"])
        XCTAssertEqual(first.stillRecording, ["A_CAM_0002.mov"])
        XCTAssertFalse(ftp.requests().contains("RETR A_CAM_0002.mov"))
        XCTAssertTrue(ftp.requests().contains("RETR A_CAM_0001.mov"))
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("A_CAM_0001.mov")), closed)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("A_CAM_0001.mov")), closed)
        let retried = ftp.requests().filter { $0 == "RETR A_CAM_0001.mov" }.count

        let second = try await DeckPull.pullOnce(endpoint: endpoint, destinations: destinations, directory: dir.url.appendingPathComponent("pull"))
        XCTAssertEqual(second.skipped, ["A_CAM_0001.mov"])
        XCTAssertTrue(second.downloaded.isEmpty)
        XCTAssertEqual(ftp.requests().filter { $0 == "RETR A_CAM_0001.mov" }.count, retried)

        deck.setTransport(status: "stopped", clipID: nil)
        let third = try await DeckPull.pullOnce(endpoint: endpoint, destinations: destinations, directory: dir.url.appendingPathComponent("pull"))
        XCTAssertEqual(third.downloaded, ["A_CAM_0002.mov"])
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("A_CAM_0002.mov")), open)
    }

    func testGrowingFileIsNotDownloaded() async throws {
        let deck = try MockHyperDeck()
        let ftp = try MockFTPServer()
        defer { deck.stop(); ftp.stop() }
        deck.setClips([HyperDeckClip(id: 1, name: "open.mov", durationTimecode: "00:00:01:00")])
        deck.setTransport(status: "stopped", clipID: nil)
        ftp.setFile(path: "open.mov", data: Data("short".utf8))
        ftp.setGrowing(path: "open.mov", by: 8)
        let dir = try TestFolder()
        defer { dir.remove() }
        let dest = try dir.folder("master")
        let endpoint = DeckEndpoint(kind: .hyperDeck, name: "HD", host: "127.0.0.1", controlPort: deck.port, ftpPort: ftp.port)
        let result = try await DeckPull.pullOnce(
            endpoint: endpoint,
            destinations: [CopyDestination(name: "Master", role: .master, path: dest.path)],
            directory: dir.url.appendingPathComponent("pull"),
            stability: 0.05
        )
        XCTAssertTrue(result.downloaded.isEmpty)
        XCTAssertTrue(result.stillRecording.contains("open.mov"))
        XCTAssertFalse(ftp.requests().contains("RETR open.mov"))
    }

    func testKiProSkipsTheRecordingFileAndWillNotEnterDataLANWhileRecording() async throws {
        let kipro = try MockKiPro()
        defer { kipro.stop() }
        kipro.setTransport(valueName: "Recording", value: "4")
        kipro.setCurrentClip("B_CAM_0002")
        kipro.setClips([
            ["clipname": "B_CAM_0001", "filename": "B_CAM_0001.mov", "duration": "00:00:10:00", "timecode": "01:00:00:00", "size": 5, "codec": "ProRes 422 HQ", "recording": false],
            ["clipname": "B_CAM_0002", "filename": "B_CAM_0002.mov", "duration": "00:00:01:00", "timecode": "01:00:10:00", "size": 4, "recording": true]
        ])
        kipro.setFile(filename: "B_CAM_0001.mov", data: Data("done!".utf8))
        kipro.setFile(filename: "B_CAM_0002.mov", data: Data("live".utf8))
        let dir = try TestFolder()
        defer { dir.remove() }
        let dest = try dir.folder("client")
        let endpoint = DeckEndpoint(kind: .kiPro, name: "Ki Pro GO", host: "127.0.0.1", controlPort: kipro.port, ftpPort: 0)
        let result = try await DeckPull.pullOnce(
            endpoint: endpoint,
            destinations: [CopyDestination(name: "Client", role: .client, path: dest.path)],
            directory: dir.url.appendingPathComponent("pull")
        )
        XCTAssertEqual(result.downloaded, ["B_CAM_0001"])
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("B_CAM_0001.mov")), Data("done!".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("B_CAM_0002.mov").path))
        let paths = kipro.paths()
        XCTAssertFalse(paths.contains { $0.contains("B_CAM_0002") })
        XCTAssertEqual(kipro.mediaStateChanges(), 0)

        kipro.setTransport(valueName: "Idle", value: "0")
        kipro.setCurrentClip("")
        kipro.setClips([
            ["clipname": "B_CAM_0001", "filename": "B_CAM_0001.mov", "size": 5],
            ["clipname": "B_CAM_0002", "filename": "B_CAM_0002.mov", "size": 4, "recording": false]
        ])
        let second = try await DeckPull.pullOnce(
            endpoint: endpoint,
            destinations: [CopyDestination(name: "Client", role: .client, path: dest.path)],
            directory: dir.url.appendingPathComponent("pull")
        )
        XCTAssertEqual(second.downloaded, ["B_CAM_0002"])
        XCTAssertGreaterThan(kipro.mediaStateChanges(), 0)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("B_CAM_0002.mov")), Data("live".utf8))
    }
}

final class ReportTests: XCTestCase {
    func testCSVPDFAndMHLContainTheShowHeaderAndChecksums() throws {
        let header = ReportHeader(client: "Northwind", show: "Opening Night", venue: "Hall A", operatorName: "Riley Chen", notes: "Night 1, two cameras")
        let journal = TransferJournal(
            algorithm: .xxHash64,
            sourceRoot: "/volumes/card",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            files: [
                FileRecord(
                    relativePath: "A001/clip 1.mov",
                    sourceSize: 1200,
                    sourceHash: "44bc2cf5ad770999",
                    destinations: [
                        DestRecord(id: UUID(), name: "Master", role: .master, state: .verified, bytesWritten: 1200, hash: "44bc2cf5ad770999", attempts: 0),
                        DestRecord(id: UUID(), name: "Backup", role: .backup, state: .failed, bytesWritten: 1200, hash: "0000000000000000", attempts: 2, error: "Hash mismatch")
                    ]
                )
            ]
        )
        let jpeg = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABALDA4MChAODQ4SERATGCgaGBYWGDEjJR0oOjM9PDkzODdASFxOQERXRTc4UG1RV19iZ2hnPk1xeXBkeFxlZ2P/2wBDARESEhgVGC8aGi9jQjhCY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2P/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAj/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAAX/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIQAxAAAAGf/9k=")!
        let report = ReportBuilder.build(
            jobName: "Card A",
            header: header,
            journal: journal,
            sourceDescription: "/volumes/card",
            startedAt: journal.startedAt,
            endedAt: journal.updatedAt,
            media: { _ in
                MediaInfo(durationSeconds: 12.5, codec: "ProRes 422 HQ", width: 1920, height: 1080, frameRate: 24000.0 / 1001.0, frameRateLabel: "24000/1001", timecode: "01:00:00:00", thumbnailJPEG: jpeg)
            }
        )
        XCTAssertEqual(report.totals.fileCount, 1)
        XCTAssertEqual(report.totals.byteCount, 1200)
        XCTAssertEqual(report.totals.failedFileCount, 1)
        XCTAssertEqual(report.outcome, .completedWithErrors)

        let csv = CSVExporter.export(report)
        XCTAssertTrue(csv.contains("Northwind"))
        XCTAssertTrue(csv.contains("Opening Night"))
        XCTAssertTrue(csv.contains("Hall A"))
        XCTAssertTrue(csv.contains("Riley Chen"))
        XCTAssertTrue(csv.contains("Night 1, two cameras"))
        XCTAssertTrue(csv.contains("A001/clip 1.mov"))
        XCTAssertTrue(csv.contains("44bc2cf5ad770999"))
        XCTAssertTrue(csv.contains("ProRes 422 HQ"))
        XCTAssertTrue(csv.contains("01:00:00:00"))
        XCTAssertTrue(csv.contains("Hash mismatch"))

        let pdf = PDFDocument.render(report)
        let text = String(decoding: pdf, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("%PDF"))
        XCTAssertTrue(text.contains("Northwind"))
        XCTAssertTrue(text.contains("Opening Night"))
        XCTAssertTrue(text.contains("44bc2cf5ad770999"))
        XCTAssertTrue(text.contains("%%EOF"))
        XCTAssertTrue(pdf.range(of: jpeg) != nil)

        let mhl = MHLExporter.xml(report: report, destinationName: "Master", scope: "Card A", created: journal.updatedAt, hostname: "dit-mac")
        XCTAssertTrue(mhl.contains("urn:ASC:MHL:v2.0"))
        XCTAssertTrue(mhl.contains("<xxh64 action=\"original\""))
        XCTAssertTrue(mhl.contains("44bc2cf5ad770999"))
        XCTAssertTrue(mhl.contains("A001/clip 1.mov"))
        XCTAssertTrue(mhl.contains("Riley Chen"))
        XCTAssertTrue(mhl.contains("Opening Night"))
        XCTAssertFalse(mhl.contains("0000000000000000"))

        let show = ReportBuilder.show(header: header, jobs: [report], generatedAt: journal.updatedAt)
        XCTAssertEqual(show.totals.byteCount, 1200)
        let showPDF = PDFDocument.renderShow(show)
        XCTAssertTrue(String(decoding: showPDF, as: UTF8.self).contains("Show report"))

        let dir = try TestFolder()
        defer { dir.remove() }
        let paths = try ReportArchive.write(report: report, to: dir.url.appendingPathComponent("report"))
        XCTAssertEqual(try ReportArchive.load(paths.json).header.show, "Opening Night")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.pdf.path))
        let folder = paths.mhl.appendingPathComponent("Master/ascmhl")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(names.contains { $0.hasSuffix(".mhl") })
        XCTAssertTrue(names.contains("ascmhl_chain.xml"))
    }

    func testFFProbeJSON() throws {
        let json = """
        {"streams":[
          {"codec_type":"video","codec_name":"prores","codec_tag_string":"apch","width":1920,"height":1080,"avg_frame_rate":"24000/1001","tags":{"timecode":"01:02:03:04"}},
          {"codec_type":"data","codec_tag_string":"tmcd","tags":{"timecode":"10:00:00:00"}}
        ],"format":{"duration":"12.5","tags":{"timecode":"09:00:00:00"}}}
        """.data(using: .utf8)!
        let info = FFProbeParse.parse(json)
        XCTAssertEqual(info.codec, "ProRes 422 HQ")
        XCTAssertEqual(info.width, 1920)
        XCTAssertEqual(info.height, 1080)
        XCTAssertEqual(info.frameRateLabel, "24000/1001")
        XCTAssertEqual(info.timecode, "10:00:00:00")
        XCTAssertEqual(info.durationSeconds, 12.5)
    }
}

final class SyncAndQueueTests: XCTestCase {
    func testSyncWithMovableClock() async throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let source = try dir.folder("watch")
        let client = try dir.folder("client")
        try dir.write(Data("take-one".utf8), "watch/day/show.mov")
        let rule = SyncRule(name: "Client", sourcePath: source.path, destinationPath: client.path, destinationName: "Client", stabilitySeconds: 4)
        let clock = TestClock(date: Date(timeIntervalSince1970: 5_000))
        let engine = SyncEngine { clock.date }
        let journal = dir.url.appendingPathComponent("sync.json")
        let pending = try await engine.scan(rule: rule, journalURL: journal)
        XCTAssertEqual(pending.unstableCount, 1)
        clock.date = Date(timeIntervalSince1970: 5_005)
        let current = try await engine.scan(rule: rule, journalURL: journal)
        XCTAssertEqual(current.currentCount, 1)
        XCTAssertEqual(current.pendingCount, 0)
        XCTAssertEqual(try Data(contentsOf: client.appendingPathComponent("day/show.mov")), Data("take-one".utf8))
        let hash = try hashFile(at: client.appendingPathComponent("day/show.mov"), using: .xxHash64)
        XCTAssertEqual(hash, hashData(Data("take-one".utf8), using: .xxHash64))
    }

    func testQueuePauseResumeAndFailureNote() async throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let source = try dir.folder("card")
        let master = try dir.folder("master")
        try dir.write(Data(repeating: 7, count: 200_000), "card/big.mov")
        let queue = try TransferQueue(storageDirectory: dir.url.appendingPathComponent("state"))
        let id = try await queue.enqueueCopy(
            name: "Card A",
            source: source,
            destinations: [CopyDestination(name: "Master", role: .master, path: master.path)],
            algorithm: .xxHash64,
            header: ReportHeader(client: "Northwind", show: "Opening Night", venue: "Hall A", operatorName: "Riley", notes: "")
        )
        var sawRunning = false
        for _ in 0..<50 {
            let phase = await queue.snapshot().first?.phase
            if phase == .running || phase == .completed {
                sawRunning = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(sawRunning)
        if await queue.snapshot().first?.phase == .running {
            await queue.pause(id)
            try await Task.sleep(nanoseconds: 80_000_000)
            let paused = await queue.snapshot().first?.phase
            if paused == .paused {
                await queue.resume(id)
            }
        }
        var finished = false
        for _ in 0..<100 {
            if let phase = await queue.snapshot().first?.phase, phase == .completed || phase == .completedWithErrors {
                finished = true
                break
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(try Data(contentsOf: master.appendingPathComponent("big.mov")), Data(repeating: 7, count: 200_000))
        let notes = await queue.recentNotes()
        XCTAssertTrue(notes.contains { $0.kind == .completed })
        let reloaded = try TransferQueue(storageDirectory: dir.url.appendingPathComponent("state"))
        let reloadedJobs = await reloaded.snapshot()
        XCTAssertEqual(reloadedJobs.first?.phase, .completed)
        XCTAssertEqual(reloadedJobs.first?.name, "Card A")
    }
}

private final class TestClock: @unchecked Sendable {
    var date: Date
    init(date: Date) { self.date = date }
}
