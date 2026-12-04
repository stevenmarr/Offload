import SwiftUI
import OffloadCore

struct SyncView: View {
    @Environment(AppModel.self) private var model
    @State private var showAdd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Client drives").font(.title2.weight(.semibold))
                    Text("A rule watches a folder and copies files after they stop growing, then verifies the copy.").font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("Add rule") { showAdd = true }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.amber)
            }
            .padding(16)
            if model.rules.isEmpty {
                EmptyState(
                    title: "No client drive yet",
                    message: "Point a rule at the folder the show is landing in and at the drive you will hand over. Pending files are still open or not copied. Current files match the source.",
                    systemImage: "externaldrive"
                )
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(model.rules) { rule in
                            RuleCard(rule: rule)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .sheet(isPresented: $showAdd) { AddRuleSheet() }
    }
}

private struct RuleCard: View {
    @Environment(AppModel.self) private var model
    var rule: SyncRule

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(rule.name).font(.headline)
                    Spacer()
                    Toggle("Enabled", isOn: enabled)
                        .toggleStyle(.switch)
                    Button("Remove") { model.removeRule(rule.id) }.buttonStyle(.borderless)
                }
                Text("\(rule.sourcePath)  →  \(rule.destinationPath)")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                let snapshot = model.syncSnapshots[rule.id]
                HStack(spacing: 16) {
                    count("Current", snapshot?.currentCount ?? 0, Theme.green)
                    count("Pending", snapshot?.pendingCount ?? 0, Theme.amber)
                    count("Still growing", snapshot?.unstableCount ?? 0, Theme.blue)
                }
                if let files = snapshot?.files.filter({ $0.disposition != .current }), !files.isEmpty {
                    ForEach(files.prefix(6)) { file in
                        HStack {
                            Text(file.relativePath).lineLimit(1)
                            Spacer()
                            Text(file.disposition.rawValue).font(.caption).foregroundStyle(Theme.muted)
                        }
                        .font(.caption)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var enabled: Binding<Bool> {
        Binding(get: { rule.enabled }, set: { value in
            var copy = rule
            copy.enabled = value
            model.updateRule(copy)
        })
    }

    private func count(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)").font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(color)
            Text(title).font(.caption).foregroundStyle(Theme.muted)
        }
    }
}

private struct AddRuleSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Client drive"
    @State private var source = ""
    @State private var destination = ""
    @State private var stability = 2.0
    @State private var algorithm = HashAlgorithm.xxHash64

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Watch a folder").font(.title2.weight(.semibold))
            TextField("Name", text: $name)
            pathRow("Source", path: source) {
                if let url = FolderPicker.choose(message: "Folder to watch") { source = url.path }
            }
            pathRow("Client drive", path: destination) {
                if let url = FolderPicker.choose(message: "Client drive") { destination = url.path }
            }
            HStack {
                Text("Wait until the file size is unchanged for")
                TextField("Seconds", value: $stability, format: .number)
                    .frame(width: 60)
                Text("seconds")
            }
            .font(.callout)
            Picker("Checksum", selection: $algorithm) {
                ForEach(HashAlgorithm.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.amber)
                    .disabled(source.isEmpty || destination.isEmpty || name.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Theme.background)
    }

    private func pathRow(_ title: String, path: String, choose: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title).font(.caption).foregroundStyle(Theme.muted)
                Text(path.isEmpty ? "Not chosen" : path).lineLimit(1)
            }
            Spacer()
            Button("Choose", action: choose)
        }
    }

    private func save() {
        model.addRule(SyncRule(
            name: name,
            sourcePath: source,
            destinationPath: destination,
            destinationName: name,
            algorithm: algorithm,
            stabilitySeconds: stability,
            enabled: true
        ))
        dismiss()
    }
}
