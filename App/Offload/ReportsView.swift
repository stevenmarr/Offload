import SwiftUI
import AppKit
import OffloadCore

struct ReportsView: View {
    @Environment(AppModel.self) private var model
    @State private var exportError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Reports").font(.title2.weight(.semibold))
                Spacer()
                Button("Export show") { exportShow() }
                    .disabled(showReports.isEmpty)
            }
            .padding(16)
            if model.reports.isEmpty {
                EmptyState(
                    title: "No reports yet",
                    message: "A report is written when a job finishes: file list, duration, codec, checksums, and whether each drive verified. You can export PDF, CSV, or an ASC MHL.",
                    systemImage: "doc.text"
                )
            } else {
                HStack(spacing: 0) {
                    List(model.reports, selection: Bindable(model).selectedReport) { report in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(report.jobName).font(.callout.weight(.semibold))
                            Text(report.header.show.isEmpty ? "Untitled show" : report.header.show)
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                            Text("\(report.totals.fileCount) files · \(Format.bytes(report.totals.byteCount))")
                                .font(.caption2)
                                .foregroundStyle(Theme.muted)
                        }
                        .padding(.vertical, 4)
                        .tag(report.id)
                    }
                    .frame(minWidth: 240, idealWidth: 280)
                    .scrollContentBackground(.hidden)
                    Divider().overlay(Theme.line)
                    if let report = model.reports.first(where: { $0.id == model.selectedReport }) ?? model.reports.first {
                        ReportDetail(report: report)
                    }
                }
            }
        }
        .alert("Could not write the show report", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var showReports: [JobReport] {
        let show = model.header.show
        if show.isEmpty { return model.reports }
        let matching = model.reports.filter { $0.header.show == show }
        return matching.isEmpty ? model.reports : matching
    }

    private func exportShow() {
        guard let url = FolderPicker.choose(message: "Folder for the show report") else { return }
        let show = ReportBuilder.show(header: model.header, jobs: showReports)
        let stamp = ISO8601DateFormatter().string(from: show.generatedAt).replacingOccurrences(of: ":", with: "-")
        let base = url.appendingPathComponent("Offload-show-\(stamp)")
        do {
            try PDFDocument.renderShow(show).write(to: base.appendingPathExtension("pdf"))
            try CSVExporter.exportShow(show).write(to: base.appendingPathExtension("csv"), atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            exportError = error.localizedDescription
        }
    }
}

private struct ReportDetail: View {
    var report: JobReport
    @State private var exportError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.jobName).font(.title3.weight(.semibold))
                        Text("\(report.header.client)  ·  \(report.header.show)  ·  \(report.header.venue)")
                            .foregroundStyle(Theme.muted)
                        Text("Operator \(report.header.operatorName.isEmpty ? "—" : report.header.operatorName)")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Pill(text: report.outcome.rawValue, color: report.outcome == .completed ? Theme.green : Theme.amber)
                }
                if !report.header.notes.isEmpty {
                    Text(report.header.notes).font(.callout)
                }
                HStack(spacing: 18) {
                    stat("Files", "\(report.totals.fileCount)")
                    stat("Data", Format.bytes(report.totals.byteCount))
                    stat("Duration", ByteFormat.duration(report.totals.durationSeconds))
                    stat("Verified", "\(report.totals.verifiedFileCount)")
                    stat("Errors", "\(report.totals.errorCount)")
                }
                HStack {
                    Button("PDF") { export(.pdf) }
                    Button("CSV") { export(.csv) }
                    Button("ASC MHL") { export(.mhl) }
                    Spacer()
                }
                ForEach(report.files) { file in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top) {
                            if let data = file.media.thumbnailJPEG, let image = NSImage(data: data) {
                                Image(nsImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 96, height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.relativePath).font(.callout.weight(.medium))
                                Text(mediaLine(file)).font(.caption).foregroundStyle(Theme.muted)
                                Text("\(file.checksumAlgorithm.displayName)  \(file.checksum ?? "—")")
                                    .font(.caption.monospaced())
                            }
                        }
                        ForEach(file.destinations) { destination in
                            HStack {
                                Text(destination.name)
                                Text(destination.verified ? "verified" : "failed")
                                    .foregroundStyle(destination.verified ? Theme.green : Theme.red)
                                if let error = destination.error {
                                    Text(error).foregroundStyle(Theme.red).lineLimit(1)
                                }
                            }
                            .font(.caption)
                        }
                    }
                    .padding(.vertical, 6)
                    Divider().overlay(Theme.line)
                }
            }
            .padding(16)
        }
        .alert("Could not write the report", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline.monospacedDigit())
            Text(title).font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func mediaLine(_ file: ReportFileEntry) -> String {
        [
            Format.bytes(file.size),
            file.media.codec,
            file.media.resolution,
            file.media.frameRateLabel,
            file.media.timecode.map { "TC \($0)" },
            file.media.durationSeconds.map { ByteFormat.duration($0) }
        ].compactMap { $0 }.joined(separator: "   ")
    }

    private func export(_ kind: ExportKind) {
        guard let folder = FolderPicker.choose(message: "Export folder") else { return }
        let safe = report.jobName.replacingOccurrences(of: "/", with: "-")
        do {
            switch kind {
            case .pdf:
                try PDFDocument.render(report).write(to: folder.appendingPathComponent("\(safe).pdf"))
            case .csv:
                try CSVExporter.export(report).write(to: folder.appendingPathComponent("\(safe).csv"), atomically: true, encoding: .utf8)
            case .mhl:
                try MHLExporter.write(report: report, scope: safe, to: folder.appendingPathComponent("\(safe)-mhl"))
            }
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } catch {
            exportError = (error as? OffloadError)?.description ?? error.localizedDescription
        }
    }
}

private enum ExportKind { case pdf, csv, mhl }
