import SwiftUI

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
            CommandGroup(replacing: .newItem) {}
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.amber)
                    Text("Offload").font(.headline)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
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
            }
            .background(Theme.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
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
    }

    private var showSubtitle: String {
        let client = model.header.client.isEmpty ? "No client" : model.header.client
        let venue = model.header.venue.isEmpty ? "No venue" : model.header.venue
        return "\(client) · \(venue)"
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
