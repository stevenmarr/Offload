import Foundation

public enum OffloadCommand {
    public static func run(_ arguments: [String]) async throws -> Int32 {
        guard let command = arguments.first else {
            print(help)
            return 0
        }
        switch command {
        case "help", "-h", "--help":
            print(help)
            return 0
        case "hash":
            return try hash(Array(arguments.dropFirst()))
        case "copy":
            return try await copy(Array(arguments.dropFirst()))
        case "report":
            return try report(Array(arguments.dropFirst()))
        default:
            fputs("Unknown command '\(command)'.\n\(help)\n", stderr)
            return 2
        }
    }

    static let help = """
    Offload \(OffloadVersion.current) — verified media offload

    Commands:
      offload hash <file> [--hash xxh64|md5|sha1]
      offload copy --source <folder> --dest <Name>=<folder> [--dest <Name>=<folder> ...]
                   [--hash xxh64|md5|sha1] [--retries 3] [--state <folder>]
                   [--client <name>] [--show <name>] [--venue <name>] [--operator <name>] [--notes <text>]
      offload report --journal <journal.json> --format pdf|csv|mhl --output <path>
                   [--client <name>] [--show <name>] [--venue <name>] [--operator <name>] [--notes <text>]

    xxHash64 is the default. Re-running copy with the same --state folder resumes an interrupted job.
    The Mac app is Offload.xcodeproj. This command is the same engine, usable from a terminal.
    """

    private static func hash(_ args: [String]) throws -> Int32 {
        var algorithm = HashAlgorithm.xxHash64
        var file: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--hash" {
                index += 1
                guard index < args.count, let parsed = parseHash(args[index]) else {
                    throw OffloadError.io("Use --hash xxh64, md5, or sha1")
                }
                algorithm = parsed
            } else if file == nil {
                file = arg
            } else {
                throw OffloadError.io("Unexpected argument \(arg)")
            }
            index += 1
        }
        guard let file else {
            throw OffloadError.io("Give a file to hash")
        }
        let digest = try hashFile(at: URL(fileURLWithPath: file), using: algorithm)
        print("\(digest)  \(algorithm.displayName)  \(file)")
        return 0
    }

    private static func copy(_ args: [String]) async throws -> Int32 {
        var source: String?
        var destinations: [CopyDestination] = []
        var algorithm = HashAlgorithm.xxHash64
        var retries = 3
        var state: String?
        var header = ReportHeader()
        var index = 0
        while index < args.count {
            let arg = args[index]
            func value() throws -> String {
                index += 1
                guard index < args.count else { throw OffloadError.io("Missing value after \(arg)") }
                return args[index]
            }
            switch arg {
            case "--source": source = try value()
            case "--dest":
                let raw = try value()
                let parts = raw.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                    throw OffloadError.io("Use --dest Name=/path/to/drive")
                }
                let role: DestinationRole
                if destinations.isEmpty { role = .master }
                else if destinations.count == 1 { role = .backup }
                else { role = .client }
                destinations.append(CopyDestination(name: parts[0], role: role, path: URL(fileURLWithPath: parts[1]).path))
            case "--hash":
                guard let parsed = parseHash(try value()) else { throw OffloadError.io("Unknown hash") }
                algorithm = parsed
            case "--retries":
                retries = Int(try value()) ?? 3
            case "--state": state = try value()
            case "--client": header.client = try value()
            case "--show": header.show = try value()
            case "--venue": header.venue = try value()
            case "--operator": header.operatorName = try value()
            case "--notes": header.notes = try value()
            default:
                throw OffloadError.io("Unexpected argument \(arg)")
            }
            index += 1
        }
        guard let source else { throw OffloadError.io("Copy needs --source") }
        guard !destinations.isEmpty else { throw OffloadError.io("Copy needs at least one --dest") }
        let sourceURL = URL(fileURLWithPath: source)
        let stateURL: URL
        if let state {
            stateURL = URL(fileURLWithPath: state)
        } else {
            stateURL = URL(fileURLWithPath: destinations[0].path).appendingPathComponent(".offload")
        }
        let journalURL = stateURL.appendingPathComponent("journal.json")
        let reportURL = stateURL.appendingPathComponent("report")
        var request = VerifiedCopyRequest(
            sourceRoot: sourceURL,
            destinations: destinations,
            algorithm: algorithm,
            journalURL: journalURL,
            maxAttempts: retries
        )
        request.onProgress = { journal, speeds in
            let done = journal.files.reduce(0) { partial, file in
                partial + file.destinations.reduce(0) { $0 + $1.bytesWritten }
            }
            let total = journal.files.reduce(UInt64(0)) { $0 + $1.sourceSize * UInt64(max(destinations.count, 1)) }
            let fastest = speeds.values.max() ?? 0
            let rate = fastest > 0 ? String(format: "  %.1f MB/s", fastest / 1_000_000) : ""
            fputs("\r\(done)/\(total) bytes\(rate)   ", stderr)
        }
        let summary = try await VerifiedCopy.run(request)
        fputs("\n", stderr)
        let runner = FFProbeRunner()
        let report = ReportBuilder.build(
            jobName: sourceURL.lastPathComponent,
            header: header,
            journal: summary.journal,
            sourceDescription: sourceURL.path,
            startedAt: summary.journal.startedAt,
            endedAt: Date(),
            media: { record in
                runner.probe(file: childURL(sourceURL, relativePath: record.relativePath))
            }
        )
        let paths = try ReportArchive.write(report: report, to: reportURL)
        print("Verified \(report.totals.verifiedFileCount) of \(report.totals.fileCount) files")
        print("Report: \(paths.pdf.path)")
        return summary.hasFailures ? 1 : 0
    }

    private static func report(_ args: [String]) throws -> Int32 {
        var journalPath: String?
        var format = "pdf"
        var output: String?
        var header = ReportHeader()
        var index = 0
        while index < args.count {
            let arg = args[index]
            func value() throws -> String {
                index += 1
                guard index < args.count else { throw OffloadError.io("Missing value after \(arg)") }
                return args[index]
            }
            switch arg {
            case "--journal": journalPath = try value()
            case "--format": format = try value()
            case "--output": output = try value()
            case "--client": header.client = try value()
            case "--show": header.show = try value()
            case "--venue": header.venue = try value()
            case "--operator": header.operatorName = try value()
            case "--notes": header.notes = try value()
            default:
                throw OffloadError.io("Unexpected argument \(arg)")
            }
            index += 1
        }
        guard let journalPath, let output else {
            throw OffloadError.io("Report needs --journal and --output")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: journalPath))
        let journal = try OffloadJSON.decode(TransferJournal.self, from: data)
        let job = ReportBuilder.build(
            jobName: "Offload",
            header: header,
            journal: journal,
            sourceDescription: journal.sourceRoot,
            startedAt: journal.startedAt,
            endedAt: journal.updatedAt,
            media: { _ in MediaInfo() }
        )
        let destination = URL(fileURLWithPath: output)
        switch format {
        case "pdf":
            try PDFDocument.render(job).write(to: destination)
        case "csv":
            try CSVExporter.export(job).write(to: destination, atomically: true, encoding: .utf8)
        case "mhl":
            _ = try MHLExporter.write(report: job, scope: "offload", to: destination)
        default:
            throw OffloadError.io("Format must be pdf, csv, or mhl")
        }
        print(destination.path)
        return 0
    }

    private static func parseHash(_ text: String) -> HashAlgorithm? {
        switch text.lowercased() {
        case "xxh64", "xxhash64", "xxhash": return .xxHash64
        case "md5": return .md5
        case "sha1", "sha-1": return .sha1
        default: return nil
        }
    }
}
