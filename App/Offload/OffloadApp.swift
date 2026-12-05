import SwiftUI
import OffloadCore

@main
struct OffloadApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .frame(minWidth: 1080, minHeight: 700)
                .preferredColorScheme(.dark)
                .background(Theme.background)
                .task { model.start() }
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New file transfer") { model.beginTransfer(with: []) }
                    .keyboardShortcut("n", modifiers: .command)
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false
    @State private var showAbout = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VStack(spacing: 0) {
                Image("PVLLCLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: 128)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .accessibilityLabel("Performance Video LLC")
                Text("Offload")
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
                Text("Drop a card, folder, or files")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                List(AppSection.allCases, selection: $model.section) { section in
                    Label(section.rawValue, systemImage: section.symbol)
                        .tag(section)
                }
                .listStyle(.sidebar)
                Button {
                    showSettings = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.header.show.isEmpty ? "Set the show" : model.header.show)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.text)
                        Text(showSubtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .buttonStyle(.plain)
                .background(Theme.raised)
                Button("About Performance Video") { showAbout = true }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .background(Theme.sidebar)
            .transferDropTarget()
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
        } detail: {
            ZStack(alignment: .top) {
                Theme.background.ignoresSafeArea()
                switch model.section {
                case .queue: QueueView()
                case .decks: DecksView()
                case .sync: SyncView()
                case .reports: ReportsView()
                }
                if let banner = model.banner {
                    Banner(note: banner) { model.banner = nil }
                        .padding(.top, 12)
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            ShowSettingsSheet()
        }
        .sheet(isPresented: $model.presentNewTransfer) {
            NewOffloadSheet()
        }
        .sheet(isPresented: $showAbout) {
            AboutPerformanceVideo()
        }
    }

    private var showSubtitle: String {
        let client = model.header.client.isEmpty ? "No client" : model.header.client
        let venue = model.header.venue.isEmpty ? "No venue" : model.header.venue
        return "\(client) · \(venue)"
    }
}

struct TransferDropTarget: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    ZStack {
                        Theme.amber.opacity(0.18)
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Theme.amber, lineWidth: 3)
                        VStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.title)
                            Text("Drop to start a file transfer")
                                .font(.headline)
                            Text("Files, folders, or a mounted card")
                                .font(.caption)
                        }
                        .foregroundStyle(Theme.text)
                        .padding(16)
                    }
                    .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                for url in files {
                    _ = url.startAccessingSecurityScopedResource()
                }
                let chosen = files
                Task { @MainActor in
                    model.beginTransfer(with: chosen)
                }
                return true
            } isTargeted: { targeted = $0 }
    }
}

extension View {
    func transferDropTarget() -> some View {
        modifier(TransferDropTarget())
    }
}

private struct AboutPerformanceVideo: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Image("PVLLCLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 280)
            Text("Offload \(OffloadVersion.current)")
                .font(.headline)
            Text(PerformanceVideo.company)
                .font(.title3.weight(.semibold))
            Text(PerformanceVideo.phone)
            Text(PerformanceVideo.email)
            Text("Verified file transfer for live events.")
                .font(.callout)
                .foregroundStyle(Theme.muted)
            Button("Close") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(width: 420)
        .background(Theme.background)
    }
}

private struct Banner: View {
    var note: OffloadNote
    var dismiss: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: note.kind == .error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(note.kind == .error ? Theme.red : Theme.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title).font(.callout.weight(.semibold))
                Text(note.message).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button("Dismiss", action: dismiss).buttonStyle(.borderless)
        }
        .padding(12)
        .frame(maxWidth: 520)
        .background(Theme.raised)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
        .shadow(radius: 12)
    }
}
