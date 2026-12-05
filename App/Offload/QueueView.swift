import SwiftUI
import OffloadCore

struct QueueView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmRemove = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.jobs.isEmpty {
                EmptyState(
                    title: "Nothing in the queue",
                    message: "Drop a card on the sidebar, or choose files and folders. Add a master and a backup. Offload hashes the source while it copies, then reads every destination back.",
                    systemImage: "shippingbox"
                )
            } else {
                GeometryReader { geo in
                    if geo.size.width > 880 {
                        HStack(spacing: 0) {
                            jobList.frame(width: 300)
                            Divider().overlay(Theme.line)
                            jobDetail
                        }
                    } else {
                        VStack(spacing: 0) {
                            jobList.frame(height: 220)
                            Divider().overlay(Theme.line)
                            jobDetail
                        }
                    }
                }
            }
        }
        .transferDropTarget()
    }

    private var header: some View {
        HStack {
            Text("Queue").font(.title2.weight(.semibold))
            Spacer()
            if let job = selected {
                if job.phase == .running {
                    Button("Pause") { Task { await model.pause(job.id) } }
                }
                if job.phase == .paused || job.phase == .failed || job.phase == .cancelled {
                    Button("Resume") { Task { await model.resume(job.id) } }
                }
                if job.phase == .queued || job.phase == .running || job.phase == .paused {
                    Button("Cancel") { Task { await model.cancel(job.id) } }
                }
                if TransferQueue.canRemove(phase: job.phase) {
                    Button("Remove") { confirmRemove = true }
                }
            }
            Button("New file transfer") { model.beginTransfer(with: []) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.amber)
        }
        .padding(16)
        .confirmationDialog("Remove this transfer from the queue?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove from queue", role: .destructive) {
                if let job = selected {
                    Task { try? await model.removeJob(job.id) }
                }
            }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("The job leaves the queue. Files already copied stay on the drives.")
        }
    }

    private var jobList: some View {
        List(model.jobs, selection: Bindable(model).selectedJob) { job in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(job.name).font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Pill(text: job.phase.rawValue, color: Format.phaseColor(job.phase))
                }
                Meter(fraction: fraction(job), tint: Format.phaseColor(job.phase))
                Text("\(Format.bytes(job.bytesDone)) of \(Format.bytes(job.bytesTotal))  ·  ETA \(Format.eta(job.etaSeconds))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
            .padding(.vertical, 4)
            .tag(job.id)
        }
        .scrollContentBackground(.hidden)
        .transferDropTarget()
    }

    private var jobDetail: some View {
        Group {
            if let job = selected {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        destinationRow(job)
                        fileTable(job)
                        if !job.activity.isEmpty {
                            Panel {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Activity").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                                    ForEach(Array(job.activity.suffix(8).enumerated()), id: \.offset) { _, line in
                                        Text(line).font(.caption.monospaced()).foregroundStyle(Theme.text)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(16)
                }
            } else {
                EmptyState(title: "Select a job", message: "Progress, speed, and the checksum for each destination show up here.", systemImage: "list.bullet.rectangle")
            }
        }
    }

    private func destinationRow(_ job: JobSnapshot) -> some View {
        HStack(spacing: 10) {
            ForEach(job.destinations) { destination in
                Panel {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(destination.name).font(.callout.weight(.semibold))
                            Spacer()
                            Text(destination.role.displayName).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Meter(fraction: destination.bytesTotal == 0 ? 0 : Double(destination.bytesDone) / Double(destination.bytesTotal))
                        Text("\(Format.rate(destination.bytesPerSecond))   ETA \(Format.eta(destination.etaSeconds))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.muted)
                        Text("\(destination.verifiedFiles) verified · \(destination.failedFiles) failed")
                            .font(.caption2)
                            .foregroundStyle(destination.failedFiles > 0 ? Theme.red : Theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func fileTable(_ job: JobSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("File").frame(maxWidth: .infinity, alignment: .leading)
                Text("Size").frame(width: 80, alignment: .trailing)
                Text("Status").frame(width: 90, alignment: .leading)
                Text("Checksum").frame(width: 150, alignment: .leading)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            ForEach(job.files) { file in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(file.relativePath).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(Format.bytes(file.size)).frame(width: 80, alignment: .trailing).monospacedDigit()
                        Text(file.phase.rawValue).frame(width: 90, alignment: .leading).foregroundStyle(Format.fileColor(file.phase))
                        Text(file.sourceHash.map { String($0.prefix(16)) } ?? "—")
                            .frame(width: 150, alignment: .leading)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.muted)
                    }
                    ForEach(file.destinations) { destination in
                        HStack {
                            Text(destination.name).foregroundStyle(Theme.muted)
                            Spacer()
                            Text(destination.state.rawValue).foregroundStyle(destination.state == .failed ? Theme.red : Theme.muted)
                            if let error = destination.error {
                                Text(error).lineLimit(1).foregroundStyle(Theme.red)
                            }
                        }
                        .font(.caption2)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                Divider().overlay(Theme.line)
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var selected: JobSnapshot? {
        model.jobs.first { $0.id == model.selectedJob } ?? model.jobs.first
    }

    private func fraction(_ job: JobSnapshot) -> Double {
        guard job.bytesTotal > 0 else { return job.phase == .completed ? 1 : 0 }
        return Double(job.bytesDone) / Double(job.bytesTotal)
    }
}

struct NewOffloadSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Card"
    @State private var destinations: [CopyDestination] = []
    @State private var algorithm = HashAlgorithm.xxHash64
    @State private var startError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New file transfer").font(.title2.weight(.semibold))
            Text("Copy files or a folder to every drive at once. Drop a card on the sidebar, or add files and folders here. Each destination is hashed on its own, so a bad drive does not stop the others.")
                .font(.callout)
                .foregroundStyle(Theme.muted)
            TextField("Job name", text: $name)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Sources").font(.headline)
                    Spacer()
                    Button("Add files or folders") {
                        let picked = FolderPicker.chooseSources(message: "Files or folders to transfer")
                        model.newTransferSources.append(contentsOf: picked)
                        if name == "Card", let first = picked.first {
                            name = first.lastPathComponent
                        }
                    }
                }
                if model.newTransferSources.isEmpty {
                    Text("No files yet. Add a folder, individual files, or drop a mounted card on the sidebar.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                ForEach(model.newTransferSources, id: \.path) { url in
                    HStack {
                        Image(systemName: url.hasDirectoryPath ? "folder" : "doc")
                            .foregroundStyle(Theme.amber)
                        Text(url.path).lineLimit(1).font(.caption)
                        Spacer()
                        Button("Remove") {
                            model.newTransferSources.removeAll { $0.path == url.path }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Destinations").font(.headline)
                    Spacer()
                    Button("Add drive") { addDestination() }
                }
                if destinations.isEmpty {
                    Text("Add at least the master. A backup is how you leave the show with two copies.").font(.caption).foregroundStyle(Theme.muted)
                }
                ForEach(destinations) { destination in
                    HStack {
                        Text(destination.name).frame(width: 90, alignment: .leading)
                        Text(destination.role.displayName).foregroundStyle(Theme.muted).frame(width: 70, alignment: .leading)
                        Text(destination.path).lineLimit(1).font(.caption).foregroundStyle(Theme.muted)
                        Spacer()
                        Button("Remove") { destinations.removeAll { $0.id == destination.id } }
                            .buttonStyle(.borderless)
                    }
                }
            }
            Picker("Checksum", selection: $algorithm) {
                ForEach(HashAlgorithm.allCases, id: \.self) { algorithm in
                    Text(algorithm.displayName).tag(algorithm)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Start") { Task { await start() } }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.amber)
                    .disabled(model.newTransferSources.isEmpty || destinations.isEmpty || name.isEmpty)
            }
            if let startError {
                Text(startError).font(.caption).foregroundStyle(Theme.red)
            }
        }
        .padding(24)
        .frame(width: 640)
        .background(Theme.background)
    }

    private func addDestination() {
        guard let url = FolderPicker.choose(message: "Destination drive or folder") else { return }
        let role: DestinationRole
        let label: String
        switch destinations.count {
        case 0: role = .master; label = "Master"
        case 1: role = .backup; label = "Backup"
        default: role = .client; label = "Client \(destinations.count - 1)"
        }
        destinations.append(CopyDestination(name: label, role: role, path: url.path))
    }

    private func start() async {
        do {
            try await model.startTransfer(
                name: name,
                sources: model.newTransferSources,
                destinations: destinations,
                algorithm: algorithm
            )
            dismiss()
        } catch {
            startError = (error as? OffloadError)?.description ?? String(describing: error)
        }
    }
}

struct ShowSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var header = ReportHeader()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Show").font(.title2.weight(.semibold))
            Text("These fields are stamped on every report for this show: PDF, CSV, and the ASC MHL comment.")
                .font(.callout)
                .foregroundStyle(Theme.muted)
            field("Client", text: $header.client)
            field("Show", text: $header.show)
            field("Venue", text: $header.venue)
            field("Operator", text: $header.operatorName)
            Text("Notes").font(.caption).foregroundStyle(Theme.muted)
            TextEditor(text: $header.notes)
                .font(.body)
                .frame(height: 80)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    model.header = header
                    model.saveSettings()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.amber)
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(Theme.background)
        .onAppear { header = model.header }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.muted)
            TextField(title, text: text)
        }
    }
}
