import XCTest
@testable import OffloadCore

final class SourceSelectionTests: XCTestCase {
    func testOneFolderCopiesTheWholeCard() throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let card = try dir.folder("card")
        try dir.write(Data("a".utf8), "card/A001/clip.mov")
        try dir.write(Data("b".utf8), "card/note.txt")
        let resolved = try SourceInventory.resolve([card])
        XCTAssertNil(resolved.include)
        XCTAssertEqual(resolved.files.map(\.relativePath), ["A001/clip.mov", "note.txt"])
        XCTAssertEqual(resolved.root.standardizedFileURL.path, card.standardizedFileURL.path)
    }

    func testIndividualFilesLeaveTheSiblingBehind() throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let card = try dir.folder("card")
        try dir.write(Data("a".utf8), "card/a.mov")
        try dir.write(Data("b".utf8), "card/b.wav")
        try dir.write(Data("c".utf8), "card/c.mov")
        let resolved = try SourceInventory.resolve([
            card.appendingPathComponent("a.mov"),
            card.appendingPathComponent("b.wav")
        ])
        XCTAssertEqual(Set(resolved.files.map(\.relativePath)), ["a.mov", "b.wav"])
        XCTAssertEqual(resolved.include, ["a.mov", "b.wav"])
        XCTAssertFalse(resolved.files.contains { $0.relativePath == "c.mov" })
    }

    func testMixedFileAndFolderKeepsOnlyTheSelection() throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let card = try dir.folder("card")
        try dir.write(Data("solo".utf8), "card/solo.mov")
        try dir.write(Data("inside".utf8), "card/B002/reel.mov")
        try dir.write(Data("other".utf8), "card/other.mov")
        let resolved = try SourceInventory.resolve([
            card.appendingPathComponent("solo.mov"),
            card.appendingPathComponent("B002")
        ])
        XCTAssertEqual(resolved.files.map(\.relativePath), ["B002/reel.mov", "solo.mov"])
    }

    func testSingleFileUsesItsParentAsTheRoot() throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        try dir.write(Data("clip".utf8), "card/A001/clip.mov")
        let file = dir.url.appendingPathComponent("card/A001/clip.mov")
        let resolved = try SourceInventory.resolve([file])
        XCTAssertEqual(resolved.files.map(\.relativePath), ["clip.mov"])
        XCTAssertEqual(resolved.root.lastPathComponent, "A001")
    }
}

final class ReportModelTests: XCTestCase {
    func testOverviewAndClipSheetMatchTheShow() {
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let master = UUID()
        let backup = UUID()
        var media = MediaInfo(
            durationSeconds: 2802,
            codec: "H265/HVC",
            width: 3840,
            height: 2160,
            frameRate: 60000.0 / 1001.0,
            frameRateLabel: "60000/1001",
            timecode: "15:29:52;33",
            container: "MP4",
            audioSampleRate: 48000,
            camera: "PGM",
            created: created
        )
        media.dropFrame = true
        media.bitRateBitsPerSecond = 90_000_000
        media.totalFrames = 168142
        let report = JobReport(
            header: ReportHeader(client: "Northwind", show: "Opening Night", venue: "Hall A", operatorName: "Riley Chen", notes: "Night 1"),
            jobName: "Leadership",
            sourceDescription: "/Volumes/cfast2",
            algorithm: .xxHash64,
            outcome: .completed,
            startedAt: created,
            endedAt: created.addingTimeInterval(850),
            files: [
                ReportFileEntry(
                    relativePath: "show/clip.mp4",
                    size: 34_680_000_000,
                    media: media,
                    checksumAlgorithm: .xxHash64,
                    checksum: "44bc2cf5ad770999",
                    destinations: [
                        ReportDestResult(id: master, name: "Master", role: .master, verified: true, checksum: "44bc2cf5ad770999", error: nil, path: "/Volumes/MASTER/Show"),
                        ReportDestResult(id: backup, name: "Backup", role: .backup, verified: true, checksum: "44bc2cf5ad770999", error: nil, path: "/Volumes/BACKUP/Show")
                    ],
                    errors: []
                )
            ],
            totals: ReportTotals(fileCount: 1, byteCount: 34_680_000_000, durationSeconds: 2802, verifiedFileCount: 1)
        )
        let machine = MachineSnapshot(hostName: "PV_MB", operatingSystem: "macOS 15.7.3", ramBytes: 32_000_000_000, processorCount: 12)
        let sheet = PrintableReportBuilder.make(
            job: report,
            machine: machine,
            sources: [ReportVolume(name: "cfast2", path: "/Volumes/cfast2", usedBytes: 100, availableBytes: 50)],
            destinations: [ReportVolume(name: "Master", path: "/Volumes/MASTER/Show", usedBytes: 10, availableBytes: 20)],
            measureDisk: false
        )
        XCTAssertEqual(sheet.overview.statusLabel, "Verified")
        XCTAssertEqual(sheet.overview.machine.hostName, "PV_MB")
        XCTAssertEqual(sheet.overview.machine.processorCount, 12)
        XCTAssertEqual(sheet.overview.verificationMethod, "xxHash64 read-after-write")
        XCTAssertEqual(sheet.overview.totalFiles, 1)
        XCTAssertEqual(sheet.overview.totalFolders, 1)
        XCTAssertEqual(sheet.overview.mediaFileCount, 1)
        XCTAssertEqual(sheet.overview.sources.first?.name, "cfast2")
        XCTAssertEqual(sheet.overview.formats.contains("MP4"), true)
        XCTAssertEqual(sheet.overview.resolutions, ["4K - 3840 x 2160"])
        XCTAssertEqual(sheet.overview.cameras, ["PGM"])
        XCTAssertEqual(sheet.overview.audioRates, ["48 kHz"])
        XCTAssertEqual(sheet.clips.count, 1)
        let clip = sheet.clips[0]
        XCTAssertEqual(clip.sourcePath, "/Volumes/cfast2/show/clip.mp4")
        XCTAssertEqual(clip.timecodeLine, "15:29:52;33 DF")
        XCTAssertEqual(clip.totalFrames, 168142)
        XCTAssertEqual(clip.codec, "H265/HVC")
        XCTAssertEqual(clip.bitRateBitsPerSecond, 90_000_000)
        XCTAssertEqual(clip.destinations.map { $0.path }, [
            "/Volumes/MASTER/Show/show/clip.mp4",
            "/Volumes/BACKUP/Show/show/clip.mp4"
        ])
        XCTAssertTrue(clip.destinations.allSatisfy { $0.verified })
        let pdf = PDFDocument.render(sheet)
        let text = String(decoding: pdf, as: UTF8.self)
        XCTAssertTrue(text.contains("Performance Video LLC"))
        XCTAssertTrue(text.contains("Offload \(OffloadVersion.current)"))
        XCTAssertTrue(text.contains("Northwind"))
        XCTAssertTrue(text.contains("Opening Night"))
        XCTAssertTrue(text.contains("Hall A"))
        XCTAssertTrue(text.contains("Riley Chen"))
        XCTAssertTrue(text.contains("Night 1"))
        XCTAssertTrue(text.contains("44bc2cf5ad770999"))
        XCTAssertTrue(text.contains("/Volumes/cfast2/show/clip.mp4"))
        XCTAssertTrue(text.contains("Verified"))
        XCTAssertFalse(text.contains("ShotPut"))
        XCTAssertNotNil(PerformanceVideo.logoJPEG())
        XCTAssertTrue(pdf.range(of: PerformanceVideo.logoJPEG()!) != nil)
    }

    func testCanRemoveOnlyFinishedOrStoppedJobs() {
        XCTAssertTrue(TransferQueue.canRemove(phase: .paused))
        XCTAssertTrue(TransferQueue.canRemove(phase: .cancelled))
        XCTAssertTrue(TransferQueue.canRemove(phase: .failed))
        XCTAssertTrue(TransferQueue.canRemove(phase: .completed))
        XCTAssertTrue(TransferQueue.canRemove(phase: .completedWithErrors))
        XCTAssertFalse(TransferQueue.canRemove(phase: .queued))
        XCTAssertFalse(TransferQueue.canRemove(phase: .running))
    }
}

final class RemoveFromQueueTests: XCTestCase {
    func testRemoveFinishedJobLeavesTheCopiedFile() async throws {
        let dir = try TestFolder()
        defer { dir.remove() }
        let source = try dir.folder("card")
        let master = try dir.folder("master")
        try dir.write(Data("keep-me".utf8), "card/clip.mov")
        let queue = try TransferQueue(storageDirectory: dir.url.appendingPathComponent("state"))
        let id = try await queue.enqueueCopy(
            name: "Card",
            sources: [source],
            destinations: [CopyDestination(name: "Master", role: .master, path: master.path)],
            algorithm: .xxHash64,
            header: ReportHeader(client: "Northwind", show: "Opening Night", venue: "Hall A", operatorName: "Riley", notes: "")
        )
        var finished = false
        for _ in 0..<40 {
            if let phase = await queue.snapshot().first?.phase, phase == .completed || phase == .completedWithErrors {
                finished = true
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(finished)
        let copied = master.appendingPathComponent("clip.mov")
        XCTAssertEqual(try Data(contentsOf: copied), Data("keep-me".utf8))
        try await queue.remove(id)
        let jobs = await queue.snapshot()
        XCTAssertFalse(jobs.contains { $0.id == id })
        XCTAssertEqual(try Data(contentsOf: copied), Data("keep-me".utf8))
        do {
            try await queue.remove(id)
            XCTFail("Removing a missing job should fail")
        } catch {
            XCTAssertTrue(String(describing: error).contains("not in the queue"))
        }
    }
}
