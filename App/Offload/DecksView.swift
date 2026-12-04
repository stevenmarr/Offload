import SwiftUI
import OffloadCore

struct DecksView: View {
    @Environment(AppModel.self) private var model
    @State private var showAdd = false
    @State private var selected: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Decks").font(.title2.weight(.semibold))
                Spacer()
                Button("Add deck") { showAdd = true }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.amber)
            }
            .padding(16)
            if model.decks.isEmpty {
                EmptyState(
                    title: "No recorders yet",
                    message: "Add a HyperDeck by its IP (control on 9993, files over FTP) or a Ki Pro Ultra, Go, or Mini (web API on port 80). Offload downloads a clip only after the deck closes it.",
                    systemImage: "recordingtape"
                )
            } else {
                HStack(spacing: 0) {
                    List(model.decks, selection: $selected) { deck in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(deck.endpoint.name).font(.callout.weight(.semibold))
                            Text("\(deck.endpoint.kind == .hyperDeck ? "HyperDeck" : "Ki Pro")  \(deck.endpoint.host)")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                            Pill(text: phaseLabel(deck), color: phaseColor(deck))
                        }
                        .padding(.vertical, 4)
                        .tag(deck.id)
                    }
                    .frame(width: 280)
                    .scrollContentBackground(.hidden)
                    Divider().overlay(Theme.line)
                    if let deck = model.decks.first(where: { $0.id == selected }) ?? model.decks.first {
                        DeckDetail(record: deck)
                    }
                }
            }
        }
        .sheet(isPresented: $showAdd) { AddDeckSheet() }
        .onAppear { selected = selected ?? model.decks.first?.id }
    }

    private func phaseLabel(_ deck: DeckRecord) -> String {
        guard let live = model.deckLive[deck.id] else { return "Waiting" }
        if let error = live.error, live.state == nil { return "Offline" }
        return live.state?.phase.rawValue ?? "Unknown"
    }

    private func phaseColor(_ deck: DeckRecord) -> Color {
        switch model.deckLive[deck.id]?.state?.phase {
        case .recording: return Theme.red
        case .playing: return Theme.blue
        case .stopped, .preview: return Theme.green
        default: return Theme.muted
        }
    }
}

private struct DeckDetail: View {
    @Environment(AppModel.self) private var model
    var record: DeckRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.endpoint.name).font(.title3.weight(.semibold))
                        Text(detailLine).font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle("Auto pull", isOn: autoBinding)
                        .toggleStyle(.switch)
                    Button("Pull completed") { Task { await model.pullDeck(record) } }
                        .disabled(record.destinations.isEmpty)
                }
                if let error = model.deckLive[record.id]?.error {
                    Text(error).font(.caption).foregroundStyle(Theme.red)
                }
                destinations
                clips
                HStack {
                    Spacer()
                    Button("Remove deck", role: .destructive) { model.removeDeck(record.id) }
                }
            }
            .padding(16)
        }
    }

    private var detailLine: String {
        let state = model.deckLive[record.id]?.state
        let format = state?.detail ?? ""
        let modelName = state?.model ?? (record.endpoint.kind == .hyperDeck ? "HyperDeck" : "Ki Pro")
        return "\(modelName)  \(record.endpoint.host)  \(format)"
    }

    private var destinations: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Lands on").font(.headline)
                Spacer()
                Button("Add drive") { addDrive() }
            }
            if record.destinations.isEmpty {
                Text("Choose the master and backup before pulling. A deck that is still recording is left alone.").font(.caption).foregroundStyle(Theme.muted)
            }
            ForEach(record.destinations) { destination in
                HStack {
                    Text(destination.name)
                    Text(destination.role.displayName).foregroundStyle(Theme.muted)
                    Text(destination.path).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer()
                    Button("Remove") { remove(destination.id) }.buttonStyle(.borderless)
                }
            }
        }
    }

    private var clips: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Clips").font(.headline)
            let state = model.deckLive[record.id]?.state
            if let state, !state.clips.isEmpty {
                ForEach(state.clips) { clip in
                    HStack {
                        Text(clip.name).lineLimit(1)
                        Spacer()
                        if let duration = clip.duration {
                            Text(duration).font(.caption.monospaced()).foregroundStyle(Theme.muted)
                        }
                        if RecordStateDetector().isOpen(clip, in: state) {
                            Pill(text: "Recording", color: Theme.red)
                        } else {
                            Pill(text: "Closed", color: Theme.green)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                Text("Clip list appears once the deck answers.").font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    private var autoBinding: Binding<Bool> {
        Binding(
            get: { record.autoPull },
            set: { value in
                var copy = record
                copy.autoPull = value
                model.updateDeck(copy)
            }
        )
    }

    private func addDrive() {
        guard let url = FolderPicker.choose(message: "Drive for this deck") else { return }
        var copy = record
        let role: DestinationRole = copy.destinations.isEmpty ? .master : (copy.destinations.count == 1 ? .backup : .client)
        let name = role == .master ? "Master" : (role == .backup ? "Backup" : "Client")
        copy.destinations.append(CopyDestination(name: name, role: role, path: url.path))
        model.updateDeck(copy)
    }

    private func remove(_ id: UUID) {
        var copy = record
        copy.destinations.removeAll { $0.id == id }
        model.updateDeck(copy)
    }
}

private struct AddDeckSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = "HyperDeck A"
    @State private var kind: DeckEndpoint.Kind = .hyperDeck
    @State private var host = ""
    @State private var controlPort = "9993"
    @State private var ftpPort = "21"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a deck").font(.title2.weight(.semibold))
            Text("HyperDeck uses the Ethernet protocol on 9993 and FTP for the files. Ki Pro Ultra, Go, and Mini use the web API, then HTTP download of closed clips.")
                .font(.callout)
                .foregroundStyle(Theme.muted)
            Picker("Type", selection: $kind) {
                Text("HyperDeck").tag(DeckEndpoint.Kind.hyperDeck)
                Text("Ki Pro").tag(DeckEndpoint.Kind.kiPro)
            }
            .pickerStyle(.segmented)
            .onChange(of: kind) { _, newValue in
                controlPort = newValue == .hyperDeck ? "9993" : "80"
                if newValue == .hyperDeck && name.hasPrefix("Ki Pro") { name = "HyperDeck A" }
                if newValue == .kiPro && name.hasPrefix("HyperDeck") { name = "Ki Pro" }
            }
            TextField("Name", text: $name)
            TextField("IP address", text: $host)
            HStack {
                TextField("Control port", text: $controlPort)
                if kind == .hyperDeck { TextField("FTP port", text: $ftpPort) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") { add() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.amber)
                    .disabled(host.isEmpty || name.isEmpty || UInt16(controlPort) == nil)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.background)
    }

    private func add() {
        guard let control = UInt16(controlPort) else { return }
        let endpoint = DeckEndpoint(
            kind: kind,
            name: name,
            host: host.trimmingCharacters(in: .whitespaces),
            controlPort: control,
            ftpPort: UInt16(ftpPort) ?? 21
        )
        model.addDeck(DeckRecord(endpoint: endpoint, destinations: [], autoPull: false, algorithm: .xxHash64))
        dismiss()
    }
}
