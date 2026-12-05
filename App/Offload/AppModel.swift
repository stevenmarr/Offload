import Foundation
import Observation
import OffloadCore

enum AppSection: String, CaseIterable, Identifiable {
    case queue = "Queue"
    case decks = "Decks"
    case sync = "Client drives"
    case reports = "Reports"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .queue: return "square.stack.3d.up"
        case .decks: return "recordingtape"
        case .sync: return "externaldrive.badge.checkmark"
        case .reports: return "doc.text"
        }
    }
}

struct DeckRecord: Codable, Identifiable, Equatable {
    var endpoint: DeckEndpoint
    var destinations: [CopyDestination]
    var autoPull: Bool
    var algorithm: HashAlgorithm
    var id: UUID { endpoint.id }
}

struct DeckLive: Equatable {
    var state: RemoteDeckState?
    var error: String?
    var updated: Date
}

@MainActor
@Observable
final class AppModel {
    var section: AppSection = .queue
    var jobs: [JobSnapshot] = []
    var notes: [OffloadNote] = []
    var banner: OffloadNote?
    var header: ReportHeader
    var decks: [DeckRecord]
    var deckLive: [UUID: DeckLive] = [:]
    var rules: [SyncRule]
    var syncSnapshots: [UUID: SyncSnapshot] = [:]
    var reports: [JobReport] = []
    var selectedJob: UUID?
    var selectedReport: UUID?
    var presentNewTransfer = false
    var newTransferSources: [URL] = []
    var transferError: String?

    private let queue: TransferQueue
    private let syncEngine = SyncEngine()
    private let root: URL
    private var seenNotes: Set<UUID> = []
    private var started = false

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        root = base.appendingPathComponent("Offload", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let settings = Self.loadSettings(root)
        header = settings.header
        decks = settings.decks
        rules = settings.rules
        queue = (try? TransferQueue(storageDirectory: root)) ?? {
            let fallback = FileManager.default.temporaryDirectory.appendingPathComponent("Offload-\(UUID().uuidString)")
            return try! TransferQueue(storageDirectory: fallback)
        }()
    }

    func start() {
        guard !started else { return }
        started = true
        MacNotifier.request()
        Task {
            await queue.setMediaProbe { url in
                var info = await AVFoundationMedia.probe(url: url)
                if info.codec == nil && info.durationSeconds == nil {
                    let probed = FFProbeRunner().probe(file: url)
                    if probed.codec != nil || probed.durationSeconds != nil { info = probed }
                }
                return info
            }
            let existing = await queue.recentNotes()
            seenNotes = Set(existing.map(\.id))
            let stream = await queue.updates()
            for await jobs in stream {
                self.jobs = jobs
                if selectedJob == nil { selectedJob = jobs.first?.id }
                self.notes = await queue.recentNotes()
                presentNewNotes()
                reloadReports()
            }
        }
        Task {
            while !Task.isCancelled {
                await refreshDecks()
                await refreshSync()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        reloadReports()
    }

    func saveSettings() {
        let settings = Settings(header: header, decks: decks, rules: rules)
        if let data = try? OffloadJSON.encode(settings) {
            try? data.write(to: root.appendingPathComponent("settings.json"), options: .atomic)
        }
    }

    func beginTransfer(with sources: [URL]) {
        var seen = Set<String>()
        newTransferSources = sources.filter { seen.insert($0.path).inserted }
        presentNewTransfer = true
        section = .queue
    }

    func startTransfer(name: String, sources: [URL], destinations: [CopyDestination], algorithm: HashAlgorithm) async throws {
        let id = try await queue.enqueueCopy(
            name: name,
            sources: sources,
            destinations: destinations,
            algorithm: algorithm,
            header: header
        )
        selectedJob = id
        section = .queue
        presentNewTransfer = false
        newTransferSources = []
    }

    func pause(_ id: UUID) async { await queue.pause(id) }
    func resume(_ id: UUID) async { await queue.resume(id) }
    func cancel(_ id: UUID) async { await queue.cancel(id) }

    func removeJob(_ id: UUID) async throws {
        try await queue.remove(id)
        if selectedJob == id { selectedJob = jobs.first?.id }
    }

    func addDeck(_ record: DeckRecord) {
        decks.append(record)
        saveSettings()
    }

    func updateDeck(_ record: DeckRecord) {
        if let index = decks.firstIndex(where: { $0.id == record.id }) {
            decks[index] = record
            saveSettings()
        }
    }

    func removeDeck(_ id: UUID) {
        decks.removeAll { $0.id == id }
        deckLive[id] = nil
        saveSettings()
    }

    func pullDeck(_ record: DeckRecord) async {
        guard !record.destinations.isEmpty else { return }
        let busy = await queue.hasActiveDeck(record.endpoint.id)
        guard !busy else { return }
        _ = await queue.enqueueDeck(
            name: record.endpoint.name,
            endpoint: record.endpoint,
            destinations: record.destinations,
            algorithm: record.algorithm,
            header: header
        )
        section = .queue
    }

    func addRule(_ rule: SyncRule) {
        rules.append(rule)
        saveSettings()
    }

    func updateRule(_ rule: SyncRule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
            saveSettings()
        }
    }

    func removeRule(_ id: UUID) {
        rules.removeAll { $0.id == id }
        syncSnapshots[id] = nil
        saveSettings()
    }

    func reloadReports() {
        let folder = root.appendingPathComponent("reports")
        guard let jobs = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            reports = []
            return
        }
        reports = jobs.compactMap { url in
            try? ReportArchive.load(url.appendingPathComponent("report.json"))
        }.sorted { $0.endedAt > $1.endedAt }
        if selectedReport == nil { selectedReport = reports.first?.id }
    }

    private func presentNewNotes() {
        for note in notes where seenNotes.insert(note.id).inserted {
            banner = note
            MacNotifier.post(note)
        }
    }

    private func refreshDecks() async {
        for deck in decks {
            do {
                let state = try DeckPull.fetchState(deck.endpoint)
                deckLive[deck.endpoint.id] = DeckLive(state: state, error: nil, updated: Date())
                guard deck.autoPull, !deck.destinations.isEmpty else { continue }
                let directory = root.appendingPathComponent("decks").appendingPathComponent(deck.endpoint.id.uuidString)
                let known = Set(DeckPull.transferredClips(in: directory).map(\.path))
                let fresh = RecordStateDetector().closedClips(in: state).filter { !known.contains($0.remotePath) }
                if !fresh.isEmpty, await queue.hasActiveDeck(deck.endpoint.id) == false {
                    _ = await queue.enqueueDeck(
                        name: deck.endpoint.name,
                        endpoint: deck.endpoint,
                        destinations: deck.destinations,
                        algorithm: deck.algorithm,
                        header: header,
                        stability: 0.4
                    )
                }
            } catch {
                deckLive[deck.endpoint.id] = DeckLive(state: nil, error: String(describing: error), updated: Date())
            }
        }
    }

    private func refreshSync() async {
        for rule in rules where rule.enabled {
            let journal = root.appendingPathComponent("sync").appendingPathComponent(rule.id.uuidString).appendingPathComponent("journal.json")
            if let snapshot = try? await syncEngine.scan(rule: rule, journalURL: journal) {
                syncSnapshots[rule.id] = snapshot
            }
        }
    }

    private static func loadSettings(_ root: URL) -> Settings {
        let url = root.appendingPathComponent("settings.json")
        if let data = try? Data(contentsOf: url), let settings = try? OffloadJSON.decode(Settings.self, from: data) {
            return settings
        }
        return Settings(header: ReportHeader(), decks: [], rules: [])
    }
}

private struct Settings: Codable {
    var header: ReportHeader
    var decks: [DeckRecord]
    var rules: [SyncRule]
}
