import Foundation

public enum PDFDocument {
    public static func render(_ report: JobReport) -> Data {
        var lines = headerLines(report.header, started: report.startedAt, ended: report.endedAt)
        lines.append(PDFLine(text: report.jobName, size: 14, font: .helvetica, gap: 18))
        lines.append(PDFLine(text: "Source  \(report.sourceDescription)", size: 9, font: .helvetica, gap: 12))
        lines.append(PDFLine(
            text: "\(report.algorithm.displayName)    \(report.outcome.rawValue)    \(report.totals.fileCount) files    \(ByteFormat.string(report.totals.byteCount))    \(ByteFormat.duration(report.totals.durationSeconds))",
            size: 9,
            font: .helvetica,
            gap: 16
        ))
        lines.append(contentsOf: fileLines(report.files))
        lines.append(PDFLine(
            text: "Verified \(report.totals.verifiedFileCount)    Failed \(report.totals.failedFileCount)    Errors \(report.totals.errorCount)",
            size: 11,
            font: .helvetica,
            gap: 16
        ))
        return renderDocument(title: "Offload report", lines: lines, images: images(in: report.files))
    }

    public static func renderShow(_ report: ShowReport) -> Data {
        var lines = headerLines(report.header, started: report.jobs.map(\.startedAt).min(), ended: report.generatedAt)
        lines.append(PDFLine(text: "Show report", size: 14, font: .helvetica, gap: 16))
        lines.append(PDFLine(
            text: "\(report.jobs.count) jobs    \(report.totals.fileCount) files    \(ByteFormat.string(report.totals.byteCount))",
            size: 10,
            font: .helvetica,
            gap: 16
        ))
        for job in report.jobs {
            lines.append(PDFLine(text: job.jobName, size: 12, font: .helvetica, gap: 14))
            lines.append(PDFLine(
                text: "\(stamp(job.startedAt)) – \(stamp(job.endedAt))    \(job.outcome.rawValue)",
                size: 9,
                font: .helvetica,
                gap: 12
            ))
            lines.append(contentsOf: fileLines(job.files))
        }
        return renderDocument(title: "Offload show report", lines: lines, images: images(in: report.jobs.flatMap(\.files)))
    }

    private static func headerLines(_ header: ReportHeader, started: Date?, ended: Date) -> [PDFLine] {
        [
            PDFLine(text: "Client    \(blank(header.client))", size: 11, font: .helvetica, gap: 14),
            PDFLine(text: "Show      \(blank(header.show))", size: 11, font: .helvetica, gap: 14),
            PDFLine(text: "Venue     \(blank(header.venue))", size: 11, font: .helvetica, gap: 14),
            PDFLine(text: "Operator  \(blank(header.operatorName))", size: 11, font: .helvetica, gap: 14),
            PDFLine(text: "Notes     \(blank(header.notes))", size: 11, font: .helvetica, gap: 14),
            PDFLine(
                text: "Started \(started.map(stamp) ?? "—")    Ended \(stamp(ended))",
                size: 9,
                font: .courier,
                gap: 18
            )
        ]
    }

    private static func fileLines(_ files: [ReportFileEntry]) -> [PDFLine] {
        var lines: [PDFLine] = []
        for file in files {
            lines.append(PDFLine(text: file.relativePath, size: 10, font: .helvetica, gap: 13, imageName: imageName(file)))
            let media = [
                ByteFormat.string(file.size),
                file.media.codec,
                file.media.resolution,
                file.media.frameRateLabel,
                file.media.timecode.map { "TC \($0)" },
                file.media.durationSeconds.map { ByteFormat.duration($0) }
            ].compactMap { $0 }.joined(separator: "   ")
            lines.append(PDFLine(text: media.isEmpty ? "—" : media, size: 8, font: .courier, gap: 11))
            let checksum = "\(file.checksumAlgorithm.displayName)  \(file.checksum ?? "—")"
            lines.append(PDFLine(text: checksum, size: 8, font: .courier, gap: 11))
            if file.destinations.isEmpty {
                lines.append(PDFLine(text: "No destinations", size: 8, font: .helvetica, gap: 14))
            } else {
                for destination in file.destinations {
                    let mark = destination.verified ? "verified" : "FAILED"
                    let detail = destination.error ?? destination.checksum ?? ""
                    lines.append(PDFLine(
                        text: "\(destination.name) (\(destination.role.displayName))  \(mark)  \(detail)",
                        size: 8,
                        font: .helvetica,
                        gap: 11
                    ))
                }
                lines.append(PDFLine(text: " ", size: 6, font: .helvetica, gap: 8))
            }
        }
        return lines
    }

    private static func images(in files: [ReportFileEntry]) -> [PDFImage] {
        var images: [PDFImage] = []
        var seen = Set<String>()
        for file in files {
            guard let data = file.media.thumbnailJPEG, let size = jpegSize(data) else { continue }
            guard let name = imageName(file), seen.insert(name).inserted else { continue }
            images.append(PDFImage(name: name, data: data, width: size.0, height: size.1))
        }
        return images
    }

    private static func imageName(_ file: ReportFileEntry) -> String? {
        file.media.thumbnailJPEG == nil ? nil : "Im\(stable(file.relativePath))"
    }

    private static func stable(_ text: String) -> Int {
        var hash = 5381
        for byte in text.utf8 {
            hash = ((hash << 5) &+ hash) &+ Int(byte)
        }
        return abs(hash % 100000)
    }

    private static func blank(_ text: String) -> String {
        text.isEmpty ? "—" : text
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        return formatter.string(from: date)
    }

    private static func renderDocument(title: String, lines: [PDFLine], images: [PDFImage]) -> Data {
        let pageWidth = 612
        let pageHeight = 792
        let top = 750
        let bottom = 48
        var pages: [[PDFLine]] = [[PDFLine(text: title, size: 18, font: .helvetica, gap: 26)]]
        var y = top - 26
        for line in lines {
            if y - line.gap < bottom {
                pages.append([PDFLine(text: title, size: 18, font: .helvetica, gap: 26)])
                y = top - 26
            }
            pages[pages.count - 1].append(line)
            y -= line.gap
        }

        var objects: [Data] = []
        func add(_ text: String) -> Int {
            objects.append(Data(text.utf8))
            return objects.count
        }
        func addStream(dictionary: String, stream: Data) -> Int {
            var body = Data(dictionary.utf8)
            body.append(Data("\nstream\n".utf8))
            body.append(stream)
            if !stream.isEmpty && stream.last != 10 {
                body.append(Data("\n".utf8))
            }
            body.append(Data("endstream".utf8))
            objects.append(body)
            return objects.count
        }

        _ = add("<< /Type /Catalog /Pages 2 0 R >>")
        _ = add("<< /Type /Pages /Count \(pages.count) /Kids [PLACEHOLDERS] >>")
        _ = add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        _ = add("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>")

        var imageIDs: [String: Int] = [:]
        for image in images {
            let id = addStream(
                dictionary: "<< /Type /XObject /Subtype /Image /Width \(image.width) /Height \(image.height) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length \(image.data.count) >>",
                stream: image.data
            )
            imageIDs[image.name] = id
        }

        var pageIDs: [Int] = []
        for (pageIndex, pageLines) in pages.enumerated() {
            var stream = "BT\n"
            var cursor = top
            for line in pageLines {
                cursor -= line.gap
                let font = line.font == .helvetica ? "F1" : "F2"
                stream += "/\(font) \(line.size) Tf\n1 0 0 1 40 \(cursor) Tm\n(\(pdfEscape(line.text))) Tj\n"
                if let name = line.imageName, imageIDs[name] != nil {
                    let drawY = max(bottom, cursor - 4)
                    stream += "ET\nq\n64 0 0 36 500 \(drawY) cm\n/\(name) Do\nQ\nBT\n"
                }
            }
            stream += "ET\n"
            stream += "BT /F1 8 Tf 1 0 0 1 40 28 Tm (Page \(pageIndex + 1) of \(pages.count)) Tj ET\n"
            let contentID = addStream(
                dictionary: "<< /Length \(Data(stream.utf8).count) >>",
                stream: Data(stream.utf8)
            )
            var xobjects = ""
            if !imageIDs.isEmpty {
                let pairs = imageIDs.map { "/\($0.key) \($0.value) 0 R" }.sorted().joined(separator: " ")
                xobjects = " /XObject << \(pairs) >>"
            }
            let pageID = add("""
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 \(pageWidth) \(pageHeight)] \
            /Resources << /Font << /F1 3 0 R /F2 4 0 R >>\(xobjects) >> \
            /Contents \(contentID) 0 R >>
            """)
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

    private static func pdfEscape(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x28: escaped += "\\("
            case 0x29: escaped += "\\)"
            case 0x5C: escaped += "\\\\"
            case 32...126: escaped.unicodeScalars.append(scalar)
            case 10, 13: escaped += " "
            default: escaped += "?"
            }
        }
        return escaped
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
                    if width > 0 && height > 0 { return (width, height) }
                }
            }
            index += 1
        }
        return nil
    }
}

private struct PDFLine {
    enum Font { case helvetica, courier }
    var text: String
    var size: Int
    var font: Font
    var gap: Int
    var imageName: String?
    init(text: String, size: Int, font: Font, gap: Int, imageName: String? = nil) {
        self.text = text
        self.size = size
        self.font = font
        self.gap = gap
        self.imageName = imageName
    }
}

private struct PDFImage {
    var name: String
    var data: Data
    var width: Int
    var height: Int
}
