import Foundation

public enum TransportPhase: String, Codable, Sendable, Equatable {
    case unknown
    case stopped
    case preview
    case playing
    case recording
}

public struct RemoteClip: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var remotePath: String
    public var bytes: UInt64?
    public var duration: String?
    public var timecode: String?
    public var videoFormat: String?
    public var codec: String?
    public var isRecording: Bool

    public init(
        id: String,
        name: String,
        remotePath: String,
        bytes: UInt64? = nil,
        duration: String? = nil,
        timecode: String? = nil,
        videoFormat: String? = nil,
        codec: String? = nil,
        isRecording: Bool = false
    ) {
        self.id = id
        self.name = name
        self.remotePath = remotePath
        self.bytes = bytes
        self.duration = duration
        self.timecode = timecode
        self.videoFormat = videoFormat
        self.codec = codec
        self.isRecording = isRecording
    }
}

public struct RemoteDeckState: Equatable, Sendable {
    public var phase: TransportPhase
    public var activeClipPath: String?
    public var clips: [RemoteClip]
    public var model: String?
    public var detail: String?

    public init(phase: TransportPhase, activeClipPath: String? = nil, clips: [RemoteClip], model: String? = nil, detail: String? = nil) {
        self.phase = phase
        self.activeClipPath = activeClipPath
        self.clips = clips
        self.model = model
        self.detail = detail
    }
}

public struct TransferredClip: Codable, Sendable, Equatable {
    public var path: String
    public var bytes: UInt64

    public init(path: String, bytes: UInt64) {
        self.path = path
        self.bytes = bytes
    }
}

/// Decides which clips are safe to copy. A clip that is recording, or is the deck's
/// active clip while the transport is in record, is never returned.
public struct RecordStateDetector: Equatable, Sendable {
    public private(set) var transferred: [TransferredClip]

    public init(transferred: [TransferredClip] = []) {
        self.transferred = transferred
    }

    public mutating func markTransferred(path: String, bytes: UInt64) {
        transferred.removeAll { $0.path == path && $0.bytes == bytes }
        transferred.append(TransferredClip(path: path, bytes: bytes))
    }

    public mutating func revoke(path: String) {
        transferred.removeAll { $0.path == path }
    }

    public func isTransferred(path: String, bytes: UInt64) -> Bool {
        transferred.contains { $0.path == path && $0.bytes == bytes }
    }

    /// Clips whose files are closed. The clip currently being recorded is omitted
    /// even if the deck has already put it in the clip list.
    public func closedClips(in state: RemoteDeckState) -> [RemoteClip] {
        state.clips.filter { !isOpen($0, in: state) }
    }

    public func recordingClips(in state: RemoteDeckState) -> [RemoteClip] {
        state.clips.filter { isOpen($0, in: state) }
    }

    public func isOpen(_ clip: RemoteClip, in state: RemoteDeckState) -> Bool {
        if clip.isRecording { return true }
        guard state.phase == .recording, let active = state.activeClipPath, !active.isEmpty else {
            return false
        }
        return clip.remotePath == active || clip.name == active || clip.id == active
    }
}
