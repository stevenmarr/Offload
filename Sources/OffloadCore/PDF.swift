import Foundation

public enum PDFDocument {
    public static func render(_ report: JobReport) -> Data {
        render(PrintableReportBuilder.make(job: report))
    }

    public static func render(_ sheet: PrintableReport) -> Data {
        let logo = PerformanceVideo.logoJPEG()
        var images: [(name: String, data: Data)] = []
        if let logo { images.append(("Logo", logo)) }
        for (index, file) in sheet.job.files.enumerated() {
            if let thumb = file.media.thumbnailJPEG {
                images.append(("Thumb\(index)", thumb))
            }
        }
        let pages = layOut(sheet, hasLogo: logo != nil)
        return assemble(pages: pages, images: images)
    }

    public static func renderShow(_ report: ShowReport) -> Data {
        let text = """
        Show report
        \(PerformanceVideo.company)
        \(report.header.client)  \(report.header.show)
        \(report.header.venue)  \(report.header.operatorName)
        \(report.jobs.count) jobs
        Offload \(OffloadVersion.current)
        """
        return assemble(pages: [paintPage(lines: text.split(separator: "\n").map(String.init))], images: [])
    }

    private static func layOut(_ sheet: PrintableReport, hasLogo: Bool) -> [String] {
        var pages: [PDFPage] = [PDFPage()]
        func page() -> PDFPage { pages[pages.count - 1] }
        func add(_ height: Double) {
            if page().y - height < 46 {
                pages.append(PDFPage())
            }
        }

        if hasLogo {
            page().image("Logo", x: 206, y: page().y - 78, width: 200, height: 72)
            page().y -= 86
        }
        page().text(PerformanceVideo.company, size: 11, font: "F1", color: muted)
        page().y -= 4
        let header = sheet.job.header
        page().text(sheet.job.jobName + " Overview", size: 16, font: "F1", color: white)
        page().text("Client   \(blank(header.client))", size: 11, font: "F1", color: white)
        page().text("Show     \(blank(header.show))", size: 11, font: "F1", color: white)
        page().text("Venue    \(blank(header.venue))", size: 11, font: "F1", color: white)
        page().text("Operator \(blank(header.operatorName))", size: 11, font: "F1", color: white)
        page().text("Dates    \(stamp(sheet.job.startedAt)) – \(stamp(sheet.job.endedAt))", size: 11, font: "F1", color: white)
        page().text("Notes    \(blank(header.notes))", size: 10, font: "F1", color: white)
        page().y -= 8

        let overview = sheet.overview
        add(78)
        let rowY = page().y - 70
        let cardW = 176.0
        drawCard(page(), x: 28, y: rowY, w: cardW, h: 64, title: "Elapsed Time", value: elapsed(overview.elapsedSeconds))
        drawCard(page(), x: 214, y: rowY, w: cardW, h: 64, title: "Status", value: overview.statusLabel)
        drawCard(page(), x: 400, y: rowY, w: cardW, h: 64, title: "Job Speed", value: speed(overview.averageBytesPerSecond))
        page().y = rowY - 10

        add(92)
        let machine = overview.machine
        let ram = ByteFormat.string(machine.ramBytes)
        let machineBody = "\(machine.hostName)\n\(machine.operatingSystem) • RAM: \(ram) • Processors: \(machine.processorCount)"
        drawCard(page(), x: 28, y: page().y - 80, w: 270, h: 74, title: "Machine", value: machineBody)
        drawCard(page(), x: 308, y: page().y - 80, w: 276, h: 74, title: "Verification", value: overview.verificationMethod)
        page().y -= 90

        add(110)
        let sourceText = overview.sources.map(volumeLine).joined(separator: "\n")
        let destText = overview.destinations.map(volumeLine).joined(separator: "\n")
        let blockH = 36 + Double(max(overview.sources.count, overview.destinations.count, 1)) * 28
        drawCard(page(), x: 28, y: page().y - blockH, w: 270, h: blockH, title: "Sources", value: sourceText.isEmpty ? "—" : sourceText)
        drawCard(page(), x: 308, y: page().y - blockH, w: 276, h: blockH, title: "Destinations", value: destText.isEmpty ? "—" : destText)
        page().y -= blockH + 12

        add(150)
        let types = overview.fileTypes.map { "\($0.label)  \($0.fileCount) (\(ByteFormat.string($0.byteCount)))" }.joined(separator: "\n")
        let fileBody = """
        Total Size  \(ByteFormat.string(overview.totalBytes))
        (\(overview.totalBytes) bytes)
        Files \(overview.totalFiles)    Folders \(overview.totalFolders)
        \(types.isEmpty ? "—" : types)
        """
        let mediaBody = """
        Media Files  \(overview.mediaFileCount)
        Recording  \(dateSpan(overview.recordingStart, overview.recordingEnd))
        Cameras  \(overview.cameras.isEmpty ? "—" : overview.cameras.joined(separator: ", "))
        Duration  \(ByteFormat.duration(overview.totalDurationSeconds))
        Formats  \(overview.formats.isEmpty ? "—" : overview.formats.joined(separator: ", "))
        Resolutions  \(overview.resolutions.isEmpty ? "—" : overview.resolutions.joined(separator: ", "))
        Rates  \(rateLine(overview))
        """
        let detailH = 168.0
        drawCard(page(), x: 28, y: page().y - detailH, w: 270, h: detailH, title: "File Details", value: fileBody)
        drawCard(page(), x: 308, y: page().y - detailH, w: 276, h: detailH, title: "Media Details", value: mediaBody)
        page().y -= detailH + 16

        page().text("Clips", size: 13, font: "F1", color: white)
        for (index, clip) in sheet.clips.enumerated() {
            add(92)
            if sheet.job.files.indices.contains(index), sheet.job.files[index].media.thumbnailJPEG != nil {
                page().image("Thumb\(index)", x: 28, y: page().y - 40, width: 72, height: 40)
            }
            let bits = clip.bitRateBitsPerSecond.map { String(format: "%.1f Mb/s", $0 / 1_000_000) } ?? "—"
            let summary = [
                clip.fileName,
                "File Size: \(ByteFormat.string(clip.size))",
                "Date Created: \(clip.created.map(stamp) ?? "—")",
                "Media Format: \(clip.container ?? "—")",
                "Video Resolution: \(clip.resolution ?? "—")",
                "Frame Rate: \(clip.frameRateLabel ?? "—")",
                "Video Duration: \(clip.durationSeconds.map { ByteFormat.duration($0) } ?? "—")",
                "Timecode: \(clip.timecodeLine ?? "—")",
                "Total Frames: \(clip.totalFrames.map(String.init) ?? "—")",
                "Codec: \(clip.codec ?? "—")",
                "Video Bit Rate: \(bits)",
                "Checksum: \(clip.checksum ?? "—")"
            ].joined(separator: " • ")
            page().wrapped(summary, x: 108, width: 470, size: 8, font: "F2", color: white)
            page().y -= 8
        }

        page().text("File details", size: 13, font: "F1", color: white)
        for clip in sheet.clips {
            add(70)
            page().text(clip.fileName, size: 11, font: "F1", color: white)
            page().text("Full Path: \(clip.sourcePath)", size: 8, font: "F2", color: muted)
            page().text("Checksum: \(clip.checksum ?? "—")", size: 8, font: "F2", color: white)
            page().text("Date Created: \(clip.created.map(stamp) ?? "—")  •  Date Modified: \(clip.modified.map(stamp) ?? "—")  •  \(ByteFormat.string(clip.size))", size: 8, font: "F1", color: white)
            for (index, destination) in clip.destinations.enumerated() {
                let mark = destination.verified ? "Verified" : "Failed"
                page().text("Destination \(index + 1): \(destination.path)  •  Status: \(mark)  •  \(destination.name)  •  Date Created: \(destination.created.map(stamp) ?? "—")  •  Date Modified: \(destination.modified.map(stamp) ?? "—")", size: 8, font: "F2", color: destination.verified ? green : red)
                if let error = destination.error, !destination.verified {
                    page().text(error, size: 8, font: "F1", color: red)
                }
            }
            page().y -= 6
        }
        let footer = machineLine(overview.machine)
        return pages.enumerated().map { index, page in
            page.finish(machine: footer, pageNumber: index + 1, pageCount: pages.count)
        }
    }

    private static func drawCard(_ page: PDFPage, x: Double, y: Double, w: Double, h: Double, title: String, value: String) {
        page.card(x: x, y: y, w: w, h: h)
        page.raw("BT /F1 8 Tf 1 0 0 1 \(fmt(x + 8)) \(fmt(y + h - 16)) Tm (\(pdfEscape(title))) Tj ET\n", color: muted)
        var lineY = y + h - 32
        for line in value.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            page.raw("BT /F1 9 Tf 1 0 0 1 \(fmt(x + 8)) \(fmt(lineY)) Tm (\(pdfEscape(line))) Tj ET\n", color: white)
            lineY -= 12
        }
    }

    private static func volumeLine(_ volume: ReportVolume) -> String {
        let used = volume.usedBytes.map { "Used: \(ByteFormat.string($0))" } ?? "Used: —"
        let free = volume.availableBytes.map { "Available: \(ByteFormat.string($0))" } ?? "Available: —"
        return "\(volume.name)\n\(used) • \(free)"
    }

    private static func rateLine(_ overview: ReportOverview) -> String {
        let frames = overview.frameRates.joined(separator: ", ")
        let audio = overview.audioRates.joined(separator: ", ")
        return [frames, audio].filter { !$0.isEmpty }.joined(separator: "  ")
    }

    private static func dateSpan(_ start: Date?, _ end: Date?) -> String {
        switch (start, end) {
        case let (start?, end?):
            return "\(stamp(start)) - \(stamp(end))"
        case let (start?, nil):
            return stamp(start)
        default:
            return "—"
        }
    }

    private static func machineLine(_ machine: MachineSnapshot) -> String {
        "\(machine.hostName) • \(machine.operatingSystem) • \(machine.processorCount) Processors, \(ByteFormat.string(machine.ramBytes))"
    }

    private static func elapsed(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }

    private static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 1 else { return "—" }
        return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MM/dd/yyyy"
        return formatter.string(from: date)
    }

    private static func blank(_ text: String) -> String { text.isEmpty ? "—" : text }

    private static func paintPage(lines: [String]) -> String {
        var page = PDFPage()
        for line in lines {
            page.text(line, size: 12, font: "F1", color: white)
        }
        return page.finish(machine: PerformanceVideo.company, pageNumber: 1, pageCount: 1)
    }

    private static func assemble(pages: [String], images: [(name: String, data: Data)]) -> Data {
        var objects: [Data] = []
        func add(_ text: String) -> Int {
            objects.append(Data(text.utf8))
            return objects.count
        }
        func addStream(dictionary: String, stream: Data) -> Int {
            var body = Data(dictionary.utf8)
            body.append(Data("\nstream\n".utf8))
            body.append(stream)
            body.append(Data("\nendstream".utf8))
            objects.append(body)
            return objects.count
        }
        _ = add("<< /Type /Catalog /Pages 2 0 R >>")
        _ = add("<< /Type /Pages /Count 0 /Kids [] >>")
        _ = add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        _ = add("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>")
        var imageIDs: [String: Int] = [:]
        for image in images {
            guard let size = jpegSize(image.data) else { continue }
            let id = addStream(
                dictionary: "<< /Type /XObject /Subtype /Image /Width \(size.0) /Height \(size.1) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length \(image.data.count) >>",
                stream: image.data
            )
            imageIDs[image.name] = id
        }
        var pageIDs: [Int] = []
        for content in pages {
            let contentID = addStream(dictionary: "<< /Length \(Data(content.utf8).count) >>", stream: Data(content.utf8))
            let xobjects = imageIDs.map { "/\($0.key) \($0.value) 0 R" }.sorted().joined(separator: " ")
            let resources = xobjects.isEmpty
                ? "/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >>"
                : "/Resources << /Font << /F1 3 0 R /F2 4 0 R >> /XObject << \(xobjects) >> >>"
            let pageID = add("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] \(resources) /Contents \(contentID) 0 R >>")
            pageIDs.append(pageID)
        }
        let kids = pageIDs.map { "\($0) 0 R" }.joined(separator: " ")
        objects[1] = Data("<< /Type /Pages /Count \(pages.count) /Kids [\(kids)] >>".utf8)
        var output = Data("%PDF-1.4\n".utf8)
        var offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(output.count)
            output.append(Data("\(index + 1) 0 obj\n".utf8))
            output.append(object)
            output.append(Data("\nendobj\n".utf8))
        }
        let xref = output.count
        var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() {
            table += String(format: "%010d 00000 n \n", offset)
        }
        table += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        output.append(Data(table.utf8))
        return output
    }

    static func jpegSize(_ data: Data) -> (Int, Int)? {
        let bytes = [UInt8](data)
        var index = 0
        while index + 9 < bytes.count {
            if bytes[index] == 0xFF {
                let marker = bytes[index + 1]
                if marker == 0xC0 || marker == 0xC1 || marker == 0xC2 {
                    let height = (Int(bytes[index + 5]) << 8) | Int(bytes[index + 6])
                    let width = (Int(bytes[index + 7]) << 8) | Int(bytes[index + 8])
                    if width > 0, height > 0 { return (width, height) }
                }
            }
            index += 1
        }
        return nil
    }
}

private let white = (1.0, 1.0, 1.0)
private let muted = (0.78, 0.82, 0.86)
private let green = (0.45, 0.9, 0.62)
private let red = (1.0, 0.45, 0.45)

private final class PDFPage {
    var commands = ""
    var y = 748.0

    func text(_ value: String, size: Int, font: String, color: (Double, Double, Double)) {
        for line in wrap(value, width: 92) {
            raw("BT /\(font) \(size) Tf 1 0 0 1 28 \(fmt(y)) Tm (\(pdfEscape(line))) Tj ET\n", color: color)
            y -= Double(size) + 4
        }
    }

    func wrapped(_ value: String, x: Double, width: Double, size: Int, font: String, color: (Double, Double, Double)) {
        let limit = max(20, Int(width / (Double(size) * 0.5)))
        for line in wrap(value, width: limit) {
            raw("BT /\(font) \(size) Tf 1 0 0 1 \(fmt(x)) \(fmt(y)) Tm (\(pdfEscape(line))) Tj ET\n", color: color)
            y -= Double(size) + 3
        }
    }

    func card(x: Double, y: Double, w: Double, h: Double) {
        commands += "0.27 0.33 0.40 rg\n\(fmt(x)) \(fmt(y)) \(fmt(w)) \(fmt(h)) re f\n"
    }

    func image(_ name: String, x: Double, y: Double, width: Double, height: Double) {
        commands += "q\n\(fmt(width)) 0 0 \(fmt(height)) \(fmt(x)) \(fmt(y)) cm\n/\(name) Do\nQ\n"
    }

    func raw(_ text: String, color: (Double, Double, Double)) {
        commands += String(format: "%.3f %.3f %.3f rg\n", color.0, color.1, color.2)
        commands += text
    }

    func finish(machine: String, pageNumber: Int = 1, pageCount: Int = 1) -> String {
        var painted = "0.14 0.16 0.20 rg\n0 0 612 792 re f\n"
        painted += commands
        painted += String(format: "%.3f %.3f %.3f rg\n", muted.0, muted.1, muted.2)
        painted += "BT /F1 8 Tf 1 0 0 1 28 24 Tm (\(pdfEscape("Offload \(OffloadVersion.current)  •  \(PerformanceVideo.company)"))) Tj ET\n"
        painted += "BT /F1 8 Tf 1 0 0 1 250 24 Tm (\(pdfEscape(machine + "   Page \(pageNumber) of \(pageCount)"))) Tj ET\n"
        return painted
    }
}

private func wrap(_ text: String, width: Int) -> [String] {
    guard text.count > width else { return [text] }
    var lines: [String] = []
    var rest = text
    while rest.count > width {
        let index = rest.index(rest.startIndex, offsetBy: width)
        lines.append(String(rest[..<index]))
        rest = String(rest[index...])
    }
    if !rest.isEmpty { lines.append(rest) }
    return lines
}

private func fmt(_ value: Double) -> String { String(format: "%.2f", value) }

private func pdfEscape(_ text: String) -> String {
    var escaped = ""
    for scalar in text.unicodeScalars {
        switch scalar.value {
        case 0x28: escaped += "\\("
        case 0x29: escaped += "\\)"
        case 0x5C: escaped += "\\\\"
        case 10, 13: escaped += " "
        case 32...126: escaped.unicodeScalars.append(scalar)
        default: escaped += "?"
        }
    }
    return escaped
}
