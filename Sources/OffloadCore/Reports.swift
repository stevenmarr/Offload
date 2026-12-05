import Foundation

public struct MediaInfo: Sendable, Equatable {
    public var durationSeconds: Double?
    public var codec: String?
    public var width: Int?
    public var height: Int?
    public var frameRate: Double?
    public var frameRateLabel: String?
    public var timecode: String?
    public var thumbnailJPEG: Data?
    public var bitRateBitsPerSecond: Double?
    public var totalFrames: Int?
    public var dropFrame: Bool?
    public var container: String?
    public var audioSampleRate: Double?
    public var camera: String?
    public var created: Date?
    public var modified: Date?

    public init(
        durationSeconds: Double? = nil,
        codec: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        frameRate: Double? = nil,
        frameRateLabel: String? = nil,
        timecode: String? = nil,
        thumbnailJPEG: Data? = nil,
        bitRateBitsPerSecond: Double? = nil,
        totalFrames: Int? = nil,
        dropFrame: Bool? = nil,
        container: String? = nil,
        audioSampleRate: Double? = nil,
        camera: String? = nil,
        created: Date? = nil,
        modified: Date? = nil
    ) {
        self.durationSeconds = durationSeconds
        self.codec = codec
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.frameRateLabel = frameRateLabel
        self.timecode = timecode
        self.thumbnailJPEG = thumbnailJPEG
        self.bitRateBitsPerSecond = bitRateBitsPerSecond
        self.totalFrames = totalFrames
        self.dropFrame = dropFrame
        self.container = container
        self.audioSampleRate = audioSampleRate
        self.camera = camera
        self.created = created
        self.modified = modified
    }

    public var resolution: String? {
        guard let width, let height else { return nil }
        return "\(width)x\(height)"
    }
}

public struct ReportDestResult: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var role: DestinationRole
    public var verified: Bool
    public var checksum: String?
    public var error: String?
    public var path: String?
    public var created: Date?
    public var modified: Date?

    public init(id: UUID, name: String, role: DestinationRole, verified: Bool, checksum: String?, error: String?, path: String? = nil, created: Date? = nil, modified: Date? = nil) {
        self.id = id
        self.name = name
        self.role = role
        self.verified = verified
        self.checksum = checksum
        self.error = error
        self.path = path
        self.created = created
        self.modified = modified
    }
}

public struct ReportFileEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public var relativePath: String
    public var size: UInt64
    public var media: MediaInfo
    public var checksumAlgorithm: HashAlgorithm
    public var checksum: String?
    public var destinations: [ReportDestResult]
    public var errors: [String]

    public init(
        relativePath: String,
        size: UInt64,
        media: MediaInfo,
        checksumAlgorithm: HashAlgorithm,
        checksum: String?,
        destinations: [ReportDestResult],
        errors: [String]
    ) {
        self.relativePath = relativePath
        self.size = size
        self.media = media
        self.checksumAlgorithm = checksumAlgorithm
        self.checksum = checksum
        self.destinations = destinations
        self.errors = errors
    }
}

public struct ReportTotals: Codable, Sendable, Equatable {
    public var fileCount: Int
    public var byteCount: UInt64
    public var durationSeconds: Double
    public var verifiedFileCount: Int
    public var failedFileCount: Int
    public var errorCount: Int

    public init(fileCount: Int = 0, byteCount: UInt64 = 0, durationSeconds: Double = 0, verifiedFileCount: Int = 0, failedFileCount: Int = 0, errorCount: Int = 0) {
        self.fileCount = fileCount
        self.byteCount = byteCount
        self.durationSeconds = durationSeconds
        self.verifiedFileCount = verifiedFileCount
        self.failedFileCount = failedFileCount
        self.errorCount = errorCount
    }
}

public enum ReportOutcome: String, Codable, Sendable, Equatable {
    case completed
    case completedWithErrors
    case failed
    case cancelled
}

public struct JobReport: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var header: ReportHeader
    public var jobName: String
    public var sourceDescription: String
    public var algorithm: HashAlgorithm
    public var outcome: ReportOutcome
    public var startedAt: Date
    public var endedAt: Date
    public var files: [ReportFileEntry]
    public var totals: ReportTotals

    public init(
        id: UUID = UUID(),
        header: ReportHeader,
        jobName: String,
        sourceDescription: String,
        algorithm: HashAlgorithm,
        outcome: ReportOutcome,
        startedAt: Date,
        endedAt: Date,
        files: [ReportFileEntry],
        totals: ReportTotals
    ) {
        self.id = id
        self.header = header
        self.jobName = jobName
        self.sourceDescription = sourceDescription
        self.algorithm = algorithm
        self.outcome = outcome
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.files = files
        self.totals = totals
    }
}

public struct ShowReport: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var header: ReportHeader
    public var generatedAt: Date
    public var jobs: [JobReport]
    public var totals: ReportTotals

    public init(id: UUID = UUID(), header: ReportHeader, generatedAt: Date, jobs: [JobReport], totals: ReportTotals) {
        self.id = id
        self.header = header
        self.generatedAt = generatedAt
        self.jobs = jobs
        self.totals = totals
    }
}

public enum ReportBuilder {
    public static func build(
        jobName: String,
        header: ReportHeader,
        journal: TransferJournal,
        sourceDescription: String,
        startedAt: Date,
        endedAt: Date,
        outcome: ReportOutcome? = nil,
        media: (FileRecord) -> MediaInfo = { _ in MediaInfo() }
    ) -> JobReport {
        let files: [ReportFileEntry] = journal.files.map { record in
            let destinations = record.destinations.map {
                ReportDestResult(
                    id: $0.id,
                    name: $0.name,
                    role: $0.role,
                    verified: $0.state == .verified,
                    checksum: $0.hash,
                    error: $0.state == .verified ? nil : $0.error,
                    path: $0.path
                )
            }
            let errors = destinations.compactMap(\.error)
            return ReportFileEntry(
                relativePath: record.relativePath,
                size: record.sourceSize,
                media: media(record),
                checksumAlgorithm: journal.algorithm,
                checksum: record.sourceHash,
                destinations: destinations,
                errors: errors
            )
        }
        let totals = totals(for: files)
        let anyVerified = files.contains { file in file.destinations.contains(where: \.verified) }
        let resolved: ReportOutcome
        if let outcome {
            resolved = outcome
        } else if files.isEmpty || (totals.failedFileCount == 0 && totals.errorCount == 0) {
            resolved = .completed
        } else if anyVerified {
            resolved = .completedWithErrors
        } else {
            resolved = .failed
        }
        return JobReport(
            header: header,
            jobName: jobName,
            sourceDescription: sourceDescription,
            algorithm: journal.algorithm,
            outcome: resolved,
            startedAt: startedAt,
            endedAt: endedAt,
            files: files,
            totals: totals
        )
    }

    public static func show(header: ReportHeader, jobs: [JobReport], generatedAt: Date = Date()) -> ShowReport {
        let files = jobs.flatMap(\.files)
        return ShowReport(header: header, generatedAt: generatedAt, jobs: jobs, totals: totals(for: files))
    }

    public static func totals(for files: [ReportFileEntry]) -> ReportTotals {
        var totals = ReportTotals()
        totals.fileCount = files.count
        for file in files {
            totals.byteCount += file.size
            totals.durationSeconds += file.media.durationSeconds ?? 0
            totals.errorCount += file.errors.count
            if file.destinations.allSatisfy(\.verified) && !file.destinations.isEmpty {
                totals.verifiedFileCount += 1
            } else if file.destinations.contains(where: { !$0.verified }) {
                totals.failedFileCount += 1
            }
        }
        return totals
    }
}

public enum CSVExporter {
    public static func export(_ report: JobReport) -> String {
        var rows: [String] = [headerRow]
        for file in report.files {
            if file.destinations.isEmpty {
                rows.append(line(report: report, file: file, destination: nil))
            } else {
                for destination in file.destinations {
                    rows.append(line(report: report, file: file, destination: destination))
                }
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }

    public static func exportShow(_ report: ShowReport) -> String {
        var rows: [String] = [headerRow]
        for job in report.jobs {
            let text = export(job)
            let body = text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
            rows.append(contentsOf: body.map(String.init))
        }
        return rows.joined(separator: "\n") + (rows.last == "" ? "" : "\n")
    }

    private static let headerRow = [
        "client", "show", "venue", "operator", "notes", "job", "outcome",
        "relative_path", "size_bytes", "duration_seconds", "codec", "width", "height",
        "frame_rate", "timecode", "checksum_algorithm", "checksum",
        "destination", "destination_role", "verified", "destination_checksum", "error"
    ].joined(separator: ",")

    private static func line(report: JobReport, file: ReportFileEntry, destination: ReportDestResult?) -> String {
        let values: [String] = [
            report.header.client,
            report.header.show,
            report.header.venue,
            report.header.operatorName,
            report.header.notes,
            report.jobName,
            report.outcome.rawValue,
            file.relativePath,
            String(file.size),
            file.media.durationSeconds.map { String($0) } ?? "",
            file.media.codec ?? "",
            file.media.width.map(String.init) ?? "",
            file.media.height.map(String.init) ?? "",
            file.media.frameRateLabel ?? file.media.frameRate.map { String($0) } ?? "",
            file.media.timecode ?? "",
            file.checksumAlgorithm.displayName,
            file.checksum ?? "",
            destination?.name ?? "",
            destination?.role.rawValue ?? "",
            destination.map { $0.verified ? "yes" : "no" } ?? "",
            destination?.checksum ?? "",
            destination?.error ?? file.errors.joined(separator: "; ")
        ]
        return values.map(csvField).joined(separator: ",")
    }

    static func csvField(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

public enum MHLExporter {
    public static func xml(
        report: JobReport,
        destinationName: String,
        scope: String,
        created: Date = Date(),
        hostname: String = ProcessInfo.processInfo.hostName
    ) -> String {
        let stamp = mhlDate(created)
        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<hashlist version=\"2.0\" xmlns=\"urn:ASC:MHL:v2.0\">")
        lines.append("  <creatorinfo>")
        lines.append("    <creationdate>\(stamp)</creationdate>")
        lines.append("    <hostname>\(xml(hostname))</hostname>")
        lines.append("    <tool version=\"\(OffloadVersion.current)\">\(xml(OffloadVersion.toolName))</tool>")
        if !report.header.operatorName.isEmpty {
            lines.append("    <author><name>\(xml(report.header.operatorName))</name><role>DIT</role></author>")
        }
        if !report.header.venue.isEmpty {
            lines.append("    <location>\(xml(report.header.venue))</location>")
        }
        let comment = [
            "Client: \(report.header.client)",
            "Show: \(report.header.show)",
            "Venue: \(report.header.venue)",
            "Operator: \(report.header.operatorName)",
            "Notes: \(report.header.notes)"
        ].joined(separator: " | ")
        lines.append("    <comment>\(xml(comment))</comment>")
        lines.append("  </creatorinfo>")
        lines.append("  <processinfo>")
        lines.append("    <process>original</process>")
        lines.append("    <hashdate>\(stamp)</hashdate>")
        lines.append("  </processinfo>")
        lines.append("  <hashes>")
        for file in report.files {
            guard let destination = file.destinations.first(where: { $0.name == destinationName && $0.verified }),
                  let checksum = destination.checksum ?? file.checksum else { continue }
            lines.append("    <hash>")
            lines.append("      <path size=\"\(file.size)\" lastmodificationdate=\"\(stamp)\">\(xml(file.relativePath))</path>")
            lines.append("      <\(file.checksumAlgorithm.mhlElement) action=\"original\" hashdate=\"\(stamp)\">\(xml(checksum))</\(file.checksumAlgorithm.mhlElement)>")
            lines.append("    </hash>")
        }
        lines.append("  </hashes>")
        lines.append("</hashlist>")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// Writes an `ascmhl` history for every destination that verified at least one file.
    /// Returns the directory that contains the `ascmhl` folders.
    @discardableResult
    public static func write(report: JobReport, scope: String, to directory: URL, created: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = Array(Set(report.files.flatMap { $0.destinations.map(\.name) })).sorted()
        for name in names {
            let manifest = xml(report: report, destinationName: name, scope: scope, created: created)
            if !manifest.contains("<hash>") { continue }
            let safe = sanitize(name.isEmpty ? scope : name)
            let folder = directory.appendingPathComponent(safe).appendingPathComponent("ascmhl")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let filename = manifestName(scope: safe, created: created)
            let fileURL = folder.appendingPathComponent(filename)
            try manifest.write(to: fileURL, atomically: true, encoding: .utf8)
            let digest = hashData(Data(manifest.utf8), using: .xxHash64)
            let chain = chainXML(filename: filename, size: manifest.utf8.count, digest: digest, created: created)
            try chain.write(to: folder.appendingPathComponent("ascmhl_chain.xml"), atomically: true, encoding: .utf8)
        }
        return directory
    }

    static func manifestName(scope: String, created: Date) -> String {
        let date = utc(created, "yyyy-MM-dd")
        let time = utc(created, "HHmmss")
        return "0001_\(sanitize(scope))_\(date)_\(time)Z.mhl"
    }

    private static func chainXML(filename: String, size: Int, digest: String, created: Date) -> String {
        let stamp = mhlDate(created)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <hashlist version="2.0" xmlns="urn:ASC:MHL:v2.0">
          <creatorinfo>
            <creationdate>\(stamp)</creationdate>
            <tool version="\(OffloadVersion.current)">\(xml(OffloadVersion.toolName))</tool>
          </creatorinfo>
          <hashes>
            <hash>
              <path size="\(size)" lastmodificationdate="\(stamp)">\(xml(filename))</path>
              <xxh64 action="original" hashdate="\(stamp)">\(digest)</xxh64>
            </hash>
          </hashes>
        </hashlist>

        """
    }

    static func mhlDate(_ date: Date) -> String {
        utc(date, "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'")
    }

    private static func utc(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    static func sanitize(_ name: String) -> String {
        let cleaned = name.map { character -> Character in
            if character.isLetter || character.isNumber || character == "-" || character == "_" { return character }
            return "_"
        }
        let text = String(cleaned)
        return text.isEmpty ? "offload" : text
    }

    static func xml(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

public struct ReportPaths: Sendable, Equatable {
    public var directory: URL
    public var json: URL
    public var csv: URL
    public var pdf: URL
    public var mhl: URL

    public init(directory: URL, json: URL, csv: URL, pdf: URL, mhl: URL) {
        self.directory = directory
        self.json = json
        self.csv = csv
        self.pdf = pdf
        self.mhl = mhl
    }
}

public enum ReportArchive {
    public static func write(report: JobReport, to directory: URL) throws -> ReportPaths {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = directory.appendingPathComponent("report.json")
        let csv = directory.appendingPathComponent("report.csv")
        let pdf = directory.appendingPathComponent("report.pdf")
        let mhl = directory.appendingPathComponent("mhl")
        try OffloadJSON.encode(report).write(to: json, options: .atomic)
        try CSVExporter.export(report).write(to: csv, atomically: true, encoding: .utf8)
        try PDFDocument.render(report).write(to: pdf, options: .atomic)
        try MHLExporter.write(report: report, scope: report.jobName, to: mhl, created: report.endedAt)
        return ReportPaths(directory: directory, json: json, csv: csv, pdf: pdf, mhl: mhl)
    }

    public static func load(_ url: URL) throws -> JobReport {
        let data = try Data(contentsOf: url)
        return try OffloadJSON.decode(JobReport.self, from: data)
    }
}

public enum FFProbeParse {
    public static func parse(_ data: Data) -> MediaInfo {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return MediaInfo()
        }
        var info = MediaInfo()
        let streams = object["streams"] as? [[String: Any]] ?? []
        let video = streams.first { ($0["codec_type"] as? String) == "video" }
        let timecodeStream = streams.first { stream in
            let tag = (stream["codec_tag_string"] as? String)?.lowercased()
            return tag == "tmcd" || (stream["codec_type"] as? String) == "data"
        }
        if let video {
            info.codec = codecName(video)
            info.width = video["width"] as? Int
            info.height = video["height"] as? Int
            let rate = (video["avg_frame_rate"] as? String) ?? (video["r_frame_rate"] as? String)
            if let rate, let parsed = frameRate(rate) {
                info.frameRate = parsed.value
                info.frameRateLabel = parsed.label
            }
            if let frames = video["nb_frames"] as? String, let count = Int(frames) {
                info.totalFrames = count
            }
            if let bits = (video["bit_rate"] as? String).flatMap(Double.init) {
                info.bitRateBitsPerSecond = bits
            }
        }
        let audio = streams.first { ($0["codec_type"] as? String) == "audio" }
        if let sample = (audio?["sample_rate"] as? String).flatMap(Double.init) {
            info.audioSampleRate = sample
        }
        if let format = object["format"] as? [String: Any] {
            if let duration = format["duration"] as? String {
                info.durationSeconds = Double(duration)
            }
            info.container = containerName(format["format_name"] as? String)
            if info.bitRateBitsPerSecond == nil, let bits = (format["bit_rate"] as? String).flatMap(Double.init) {
                info.bitRateBitsPerSecond = bits
            }
        }
        info.timecode = tag(timecodeStream, "timecode")
            ?? tag(video, "timecode")
            ?? tag(object["format"] as? [String: Any], "timecode")
        if let timecode = info.timecode {
            info.dropFrame = timecode.contains(";")
        }
        if info.totalFrames == nil, let duration = info.durationSeconds, let rate = info.frameRate, rate > 0 {
            info.totalFrames = Int((duration * rate).rounded())
        }
        info.camera = tag(video, "com.apple.quicktime.model") ?? tag(object["format"] as? [String: Any], "com.apple.quicktime.model")
        return info
    }

    private static func containerName(_ formatName: String?) -> String? {
        guard let formatName else { return nil }
        let name = formatName.lowercased()
        if name.contains("mp4") { return "MP4" }
        if name.contains("mov") { return "MOV" }
        if name.contains("mxf") { return "MXF" }
        return formatName.split(separator: ",").first.map { String($0).uppercased() }
    }

    private static func codecName(_ stream: [String: Any]) -> String? {
        let tag = (stream["codec_tag_string"] as? String)?.lowercased()
        switch tag {
        case "apch": return "ProRes 422 HQ"
        case "apcn": return "ProRes 422"
        case "apcs": return "ProRes 422 LT"
        case "apco": return "ProRes 422 Proxy"
        case "ap4h": return "ProRes 4444"
        case "ap4x": return "ProRes 4444 XQ"
        default:
            break
        }
        if let name = stream["codec_name"] as? String, !name.isEmpty {
            return name
        }
        return stream["codec_tag_string"] as? String
    }

    private static func frameRate(_ text: String) -> (value: Double, label: String)? {
        let parts = text.split(separator: "/")
        if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den != 0 {
            let value = num / den
            if abs(value.rounded() - value) < 0.001 {
                return (value, String(Int(value.rounded())))
            }
            return (value, "\(parts[0])/\(parts[1])")
        }
        if let value = Double(text) {
            return (value, text)
        }
        return nil
    }

    private static func tag(_ stream: [String: Any]?, _ key: String) -> String? {
        guard let tags = stream?["tags"] as? [String: Any] else { return nil }
        if let value = tags[key] as? String, !value.isEmpty { return value }
        return nil
    }
}

public struct FFProbeRunner: Sendable {
    public var executable: String
    public init(executable: String = "ffprobe") {
        self.executable = executable
    }

    public func probe(file: URL) -> MediaInfo {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            executable, "-v", "quiet", "-print_format", "json",
            "-show_format", "-show_streams", file.path
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 { return MediaInfo() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return FFProbeParse.parse(data)
        } catch {
            return MediaInfo()
        }
    }
}

extension MediaInfo: Codable {
    private enum CodingKeys: String, CodingKey {
        case durationSeconds, codec, width, height, frameRate, frameRateLabel, timecode, thumbnailJPEG
        case bitRateBitsPerSecond, totalFrames, dropFrame, container, audioSampleRate, camera, created, modified
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        durationSeconds = try box.decodeIfPresent(Double.self, forKey: .durationSeconds)
        codec = try box.decodeIfPresent(String.self, forKey: .codec)
        width = try box.decodeIfPresent(Int.self, forKey: .width)
        height = try box.decodeIfPresent(Int.self, forKey: .height)
        frameRate = try box.decodeIfPresent(Double.self, forKey: .frameRate)
        frameRateLabel = try box.decodeIfPresent(String.self, forKey: .frameRateLabel)
        timecode = try box.decodeIfPresent(String.self, forKey: .timecode)
        thumbnailJPEG = try box.decodeIfPresent(Data.self, forKey: .thumbnailJPEG)
        bitRateBitsPerSecond = try box.decodeIfPresent(Double.self, forKey: .bitRateBitsPerSecond)
        totalFrames = try box.decodeIfPresent(Int.self, forKey: .totalFrames)
        dropFrame = try box.decodeIfPresent(Bool.self, forKey: .dropFrame)
        container = try box.decodeIfPresent(String.self, forKey: .container)
        audioSampleRate = try box.decodeIfPresent(Double.self, forKey: .audioSampleRate)
        camera = try box.decodeIfPresent(String.self, forKey: .camera)
        created = try box.decodeIfPresent(Date.self, forKey: .created)
        modified = try box.decodeIfPresent(Date.self, forKey: .modified)
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try box.encodeIfPresent(codec, forKey: .codec)
        try box.encodeIfPresent(width, forKey: .width)
        try box.encodeIfPresent(height, forKey: .height)
        try box.encodeIfPresent(frameRate, forKey: .frameRate)
        try box.encodeIfPresent(frameRateLabel, forKey: .frameRateLabel)
        try box.encodeIfPresent(timecode, forKey: .timecode)
        try box.encodeIfPresent(thumbnailJPEG, forKey: .thumbnailJPEG)
        try box.encodeIfPresent(bitRateBitsPerSecond, forKey: .bitRateBitsPerSecond)
        try box.encodeIfPresent(totalFrames, forKey: .totalFrames)
        try box.encodeIfPresent(dropFrame, forKey: .dropFrame)
        try box.encodeIfPresent(container, forKey: .container)
        try box.encodeIfPresent(audioSampleRate, forKey: .audioSampleRate)
        try box.encodeIfPresent(camera, forKey: .camera)
        try box.encodeIfPresent(created, forKey: .created)
        try box.encodeIfPresent(modified, forKey: .modified)
    }
}

extension ReportDestResult: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, role, verified, checksum, error, path, created, modified
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        role = try container.decode(DestinationRole.self, forKey: .role)
        verified = try container.decode(Bool.self, forKey: .verified)
        checksum = try container.decodeIfPresent(String.self, forKey: .checksum)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        created = try container.decodeIfPresent(Date.self, forKey: .created)
        modified = try container.decodeIfPresent(Date.self, forKey: .modified)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(role, forKey: .role)
        try container.encode(verified, forKey: .verified)
        try container.encodeIfPresent(checksum, forKey: .checksum)
        try container.encodeIfPresent(error, forKey: .error)
        try container.encodeIfPresent(path, forKey: .path)
        try container.encodeIfPresent(created, forKey: .created)
        try container.encodeIfPresent(modified, forKey: .modified)
    }
}

public enum ByteFormat {
    public static func string(_ bytes: UInt64) -> String {
        if bytes < 1000 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var value = Double(bytes)
        var name = "B"
        for unit in units {
            value /= 1000
            name = unit
            if value < 1000 { break }
        }
        return String(format: "%.2f %@", value, name)
    }

    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
}
