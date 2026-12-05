import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum PerformanceVideo {
    public static let company = "Performance Video LLC"
    public static let phone = "(303) 386-2425"
    public static let email = "Steven@performance-video.com"

    public static func logoJPEG() -> Data? {
        guard let url = Bundle.module.url(forResource: "PVLLC-Logo", withExtension: "jpg") else { return nil }
        return try? Data(contentsOf: url)
    }
}

public struct MachineSnapshot: Equatable, Sendable {
    public var hostName: String
    public var operatingSystem: String
    public var ramBytes: UInt64
    public var processorCount: Int

    public init(hostName: String, operatingSystem: String, ramBytes: UInt64, processorCount: Int) {
        self.hostName = hostName
        self.operatingSystem = operatingSystem
        self.ramBytes = ramBytes
        self.processorCount = processorCount
    }
}

public enum HostMachine {
    public static func current() -> MachineSnapshot {
        let process = ProcessInfo.processInfo
        let version = process.operatingSystemVersion
        let number = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #if os(macOS)
        let system = "macOS \(number)"
        #else
        let system = number
        #endif
        return MachineSnapshot(
            hostName: process.hostName,
            operatingSystem: system,
            ramBytes: process.physicalMemory,
            processorCount: process.activeProcessorCount
        )
    }
}

public struct DiskSpace: Equatable, Sendable {
    public var totalBytes: UInt64
    public var availableBytes: UInt64
    public var usedBytes: UInt64

    public init(totalBytes: UInt64, availableBytes: UInt64, usedBytes: UInt64) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.usedBytes = usedBytes
    }
}

public enum DiskSpaceReader {
    public static func read(_ path: String) -> DiskSpace? {
        var stats = statvfs()
        guard statvfs(path, &stats) == 0 else { return nil }
        let unit = UInt64(stats.f_frsize)
        let total = UInt64(stats.f_blocks) * unit
        let available = UInt64(stats.f_bavail) * unit
        let used = total > available ? total - available : 0
        return DiskSpace(totalBytes: total, availableBytes: available, usedBytes: used)
    }
}

public struct ReportVolume: Equatable, Sendable {
    public var name: String
    public var path: String
    public var usedBytes: UInt64?
    public var availableBytes: UInt64?

    public init(name: String, path: String, usedBytes: UInt64? = nil, availableBytes: UInt64? = nil) {
        self.name = name
        self.path = path
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
    }
}

public struct FileTypeTotal: Equatable, Sendable {
    public var label: String
    public var fileCount: Int
    public var byteCount: UInt64

    public init(label: String, fileCount: Int, byteCount: UInt64) {
        self.label = label
        self.fileCount = fileCount
        self.byteCount = byteCount
    }
}

public struct ReportOverview: Equatable, Sendable {
    public var elapsedSeconds: Double
    public var statusLabel: String
    public var averageBytesPerSecond: Double
    public var machine: MachineSnapshot
    public var verificationMethod: String
    public var sources: [ReportVolume]
    public var destinations: [ReportVolume]
    public var totalBytes: UInt64
    public var totalFiles: Int
    public var totalFolders: Int
    public var fileTypes: [FileTypeTotal]
    public var mediaFileCount: Int
    public var recordingStart: Date?
    public var recordingEnd: Date?
    public var cameras: [String]
    public var totalDurationSeconds: Double
    public var formats: [String]
    public var resolutions: [String]
    public var frameRates: [String]
    public var audioRates: [String]

    public init(
        elapsedSeconds: Double,
        statusLabel: String,
        averageBytesPerSecond: Double,
        machine: MachineSnapshot,
        verificationMethod: String,
        sources: [ReportVolume],
        destinations: [ReportVolume],
        totalBytes: UInt64,
        totalFiles: Int,
        totalFolders: Int,
        fileTypes: [FileTypeTotal],
        mediaFileCount: Int,
        recordingStart: Date?,
        recordingEnd: Date?,
        cameras: [String],
        totalDurationSeconds: Double,
        formats: [String],
        resolutions: [String],
        frameRates: [String],
        audioRates: [String]
    ) {
        self.elapsedSeconds = elapsedSeconds
        self.statusLabel = statusLabel
        self.averageBytesPerSecond = averageBytesPerSecond
        self.machine = machine
        self.verificationMethod = verificationMethod
        self.sources = sources
        self.destinations = destinations
        self.totalBytes = totalBytes
        self.totalFiles = totalFiles
        self.totalFolders = totalFolders
        self.fileTypes = fileTypes
        self.mediaFileCount = mediaFileCount
        self.recordingStart = recordingStart
        self.recordingEnd = recordingEnd
        self.cameras = cameras
        self.totalDurationSeconds = totalDurationSeconds
        self.formats = formats
        self.resolutions = resolutions
        self.frameRates = frameRates
        self.audioRates = audioRates
    }
}

public struct ClipDestinationSheet: Equatable, Sendable {
    public var name: String
    public var path: String
    public var verified: Bool
    public var created: Date?
    public var modified: Date?
    public var error: String?

    public init(name: String, path: String, verified: Bool, created: Date? = nil, modified: Date? = nil, error: String? = nil) {
        self.name = name
        self.path = path
        self.verified = verified
        self.created = created
        self.modified = modified
        self.error = error
    }
}

public struct ClipSheet: Equatable, Sendable, Identifiable {
    public var id: String { relativePath }
    public var relativePath: String
    public var fileName: String
    public var size: UInt64
    public var created: Date?
    public var modified: Date?
    public var container: String?
    public var resolution: String?
    public var frameRateLabel: String?
    public var durationSeconds: Double?
    public var timecode: String?
    public var dropFrameLabel: String?
    public var totalFrames: Int?
    public var codec: String?
    public var bitRateBitsPerSecond: Double?
    public var sourcePath: String
    public var checksum: String?
    public var destinations: [ClipDestinationSheet]

    public init(
        relativePath: String,
        fileName: String,
        size: UInt64,
        created: Date? = nil,
        modified: Date? = nil,
        container: String? = nil,
        resolution: String? = nil,
        frameRateLabel: String? = nil,
        durationSeconds: Double? = nil,
        timecode: String? = nil,
        dropFrameLabel: String? = nil,
        totalFrames: Int? = nil,
        codec: String? = nil,
        bitRateBitsPerSecond: Double? = nil,
        sourcePath: String,
        checksum: String? = nil,
        destinations: [ClipDestinationSheet]
    ) {
        self.relativePath = relativePath
        self.fileName = fileName
        self.size = size
        self.created = created
        self.modified = modified
        self.container = container
        self.resolution = resolution
        self.frameRateLabel = frameRateLabel
        self.durationSeconds = durationSeconds
        self.timecode = timecode
        self.dropFrameLabel = dropFrameLabel
        self.totalFrames = totalFrames
        self.codec = codec
        self.bitRateBitsPerSecond = bitRateBitsPerSecond
        self.sourcePath = sourcePath
        self.checksum = checksum
        self.destinations = destinations
    }

    public var timecodeLine: String? {
        guard let timecode else { return nil }
        if let dropFrameLabel { return "\(timecode) \(dropFrameLabel)" }
        return timecode
    }
}

public struct PrintableReport: Equatable, Sendable {
    public var job: JobReport
    public var overview: ReportOverview
    public var clips: [ClipSheet]

    public init(job: JobReport, overview: ReportOverview, clips: [ClipSheet]) {
        self.job = job
        self.overview = overview
        self.clips = clips
    }
}

public enum PrintableReportBuilder {
    public static func make(
        job: JobReport,
        machine: MachineSnapshot = HostMachine.current(),
        sources: [ReportVolume]? = nil,
        destinations: [ReportVolume]? = nil,
        measureDisk: Bool = true
    ) -> PrintableReport {
        let elapsed = max(0, job.endedAt.timeIntervalSince(job.startedAt))
        let speed = elapsed > 0.05 ? Double(job.totals.byteCount) / elapsed : 0
        let clips = job.files.map { clipSheet(for: $0, job: job, measureDisk: measureDisk) }
        let dates = clips.compactMap(\.created)
        let overview = ReportOverview(
            elapsedSeconds: elapsed,
            statusLabel: statusLabel(job),
            averageBytesPerSecond: speed,
            machine: machine,
            verificationMethod: "\(job.algorithm.displayName) read-after-write",
            sources: sources ?? measuredSources(job, measureDisk: measureDisk),
            destinations: destinations ?? measuredDestinations(clips, measureDisk: measureDisk),
            totalBytes: job.totals.byteCount,
            totalFiles: job.files.count,
            totalFolders: folderCount(job.files.map(\.relativePath)),
            fileTypes: fileTypes(job.files),
            mediaFileCount: job.files.filter(isMedia).count,
            recordingStart: dates.min(),
            recordingEnd: dates.max(),
            cameras: unique(job.files.compactMap(\.media.camera)),
            totalDurationSeconds: job.files.reduce(0) { $0 + ($1.media.durationSeconds ?? 0) },
            formats: unique(clips.flatMap { [$0.container, $0.codec].compactMap { $0 } }),
            resolutions: unique(clips.compactMap(\.resolution)),
            frameRates: unique(clips.compactMap(\.frameRateLabel).map { $0.contains("FPS") ? $0 : "\($0) FPS" }),
            audioRates: unique(job.files.compactMap { sample in
                sample.media.audioSampleRate.map { rate in
                    rate >= 1000 ? String(format: "%.0f kHz", rate / 1000) : String(format: "%.0f Hz", rate)
                }
            })
        )
        return PrintableReport(job: job, overview: overview, clips: clips)
    }

    static func statusLabel(_ job: JobReport) -> String {
        switch job.outcome {
        case .completed: return "Verified"
        case .completedWithErrors: return "Completed with errors"
        case .failed: return "Failed"
        case .cancelled: return "Canceled"
        }
    }

    private static func clipSheet(for file: ReportFileEntry, job: JobReport, measureDisk: Bool) -> ClipSheet {
        let sourcePath = joining(job.sourceDescription, file.relativePath)
        var created = file.media.created
        var modified = file.media.modified
        if measureDisk, created == nil || modified == nil {
            let stamped = fileDates(sourcePath)
            created = created ?? stamped.0
            modified = modified ?? stamped.1
        }
        let drop = file.media.dropFrame ?? file.media.timecode.map { $0.contains(";") }
        let frames = file.media.totalFrames ?? computedFrames(file.media)
        return ClipSheet(
            relativePath: file.relativePath,
            fileName: URL(fileURLWithPath: file.relativePath).lastPathComponent,
            size: file.size,
            created: created,
            modified: modified,
            container: file.media.container ?? container(for: file.relativePath),
            resolution: prettyResolution(file.media),
            frameRateLabel: file.media.frameRateLabel ?? file.media.frameRate.map { String(format: "%.2f", $0) },
            durationSeconds: file.media.durationSeconds,
            timecode: file.media.timecode,
            dropFrameLabel: drop.map { $0 ? "DF" : "NDF" },
            totalFrames: frames,
            codec: file.media.codec,
            bitRateBitsPerSecond: file.media.bitRateBitsPerSecond,
            sourcePath: sourcePath,
            checksum: file.checksum,
            destinations: file.destinations.map { destination in
                let path = destination.path.map { joining($0, file.relativePath) } ?? destination.name
                var destCreated = destination.created
                var destModified = destination.modified
                if measureDisk, destination.path != nil, destCreated == nil || destModified == nil {
                    let stamped = fileDates(path)
                    destCreated = destCreated ?? stamped.0
                    destModified = destModified ?? stamped.1
                }
                return ClipDestinationSheet(
                    name: destination.name,
                    path: path,
                    verified: destination.verified,
                    created: destCreated,
                    modified: destModified,
                    error: destination.error
                )
            }
        )
    }

    private static func computedFrames(_ media: MediaInfo) -> Int? {
        guard let duration = media.durationSeconds, let rate = media.frameRate, rate > 0 else { return nil }
        return Int((duration * rate).rounded())
    }

    private static func prettyResolution(_ media: MediaInfo) -> String? {
        guard let width = media.width, let height = media.height else { return nil }
        if width >= 3800 && height >= 2000 { return "4K - \(width) x \(height)" }
        if width >= 1800 && height >= 1000 { return "HD - \(width) x \(height)" }
        return "\(width) x \(height)"
    }

    private static func container(for path: String) -> String? {
        let ext = URL(fileURLWithPath: path).pathExtension
        guard !ext.isEmpty else { return nil }
        return ext.uppercased()
    }

    private static func isMedia(_ file: ReportFileEntry) -> Bool {
        if file.media.codec != nil || file.media.width != nil { return true }
        let ext = URL(fileURLWithPath: file.relativePath).pathExtension.lowercased()
        return ["mov", "mp4", "mxf", "mts", "m4v", "avi", "mkv", "r3d"].contains(ext)
    }

    private static func folderCount(_ paths: [String]) -> Int {
        Set(paths.compactMap { path -> String? in
            let parent = (path as NSString).deletingLastPathComponent
            return parent.isEmpty ? nil : parent
        }).count
    }

    private static func fileTypes(_ files: [ReportFileEntry]) -> [FileTypeTotal] {
        var buckets: [String: (Int, UInt64)] = [:]
        for file in files {
            let label = container(for: file.relativePath) ?? "FILE"
            let current = buckets[label] ?? (0, 0)
            buckets[label] = (current.0 + 1, current.1 + file.size)
        }
        return buckets.map { FileTypeTotal(label: $0.key, fileCount: $0.value.0, byteCount: $0.value.1) }
            .sorted { $0.label < $1.label }
    }

    private static func measuredSources(_ job: JobReport, measureDisk: Bool) -> [ReportVolume] {
        let path = job.sourceDescription
        let name = URL(fileURLWithPath: path).lastPathComponent
        let space = measureDisk ? DiskSpaceReader.read(path) : nil
        return [ReportVolume(name: name.isEmpty ? path : name, path: path, usedBytes: space?.usedBytes, availableBytes: space?.availableBytes)]
    }

    private static func measuredDestinations(_ clips: [ClipSheet], measureDisk: Bool) -> [ReportVolume] {
        var volumes: [String: ReportVolume] = [:]
        for clip in clips {
            for destination in clip.destinations where destination.path.hasPrefix("/") {
                if volumes[destination.name] != nil { continue }
                let root = URL(fileURLWithPath: destination.path).deletingLastPathComponent().path
                let space = measureDisk ? DiskSpaceReader.read(root) : nil
                volumes[destination.name] = ReportVolume(
                    name: destination.name,
                    path: root,
                    usedBytes: space?.usedBytes,
                    availableBytes: space?.availableBytes
                )
            }
        }
        return volumes.values.sorted { $0.name < $1.name }
    }

    private static func fileDates(_ path: String) -> (Date?, Date?) {
        guard let values = try? FileManager.default.attributesOfItem(atPath: path) else { return (nil, nil) }
        return (values[.creationDate] as? Date, values[.modificationDate] as? Date)
    }

    private static func joining(_ root: String, _ relative: String) -> String {
        if root.hasSuffix("/") { return root + relative }
        return root + "/" + relative
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
