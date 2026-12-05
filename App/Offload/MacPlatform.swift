import AppKit
import AVFoundation
import CoreMedia
import ImageIO
import UniformTypeIdentifiers
import UserNotifications
import OffloadCore

enum FolderPicker {
    static func choose(message: String) -> URL? {
        chooseSources(message: message, files: false).first
    }

    /// Files and folders together, including a mounted card. Multiple selection.
    static func chooseSources(message: String, files: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = files
        panel.prompt = "Choose"
        panel.message = message
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }
}

enum MacNotifier {
    static func request() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ note: OffloadNote) {
        let content = UNMutableNotificationContent()
        content.title = note.title
        content.body = note.message
        if note.kind == .error { content.sound = .default }
        let request = UNNotificationRequest(identifier: note.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

enum AVFoundationMedia {
    static func probe(url: URL) async -> MediaInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        var info = MediaInfo()
        do {
            let duration = try await asset.load(.duration)
            if duration.isNumeric, duration.seconds.isFinite {
                info.durationSeconds = duration.seconds
            }
            let tracks = try await asset.loadTracks(withMediaType: .video)
            if let track = tracks.first {
                let size = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let rect = CGRect(origin: .zero, size: size).applying(transform)
                info.width = Int(abs(rect.width).rounded())
                info.height = Int(abs(rect.height).rounded())
                let fps = try await track.load(.nominalFrameRate)
                if fps > 0 {
                    info.frameRate = Double(fps)
                    info.frameRateLabel = String(format: "%.3f", fps)
                }
                let descriptions = try await track.load(.formatDescriptions)
                if let description = descriptions.first {
                    info.codec = codecName(CMFormatDescriptionGetMediaSubType(description))
                }
            }
            info.timecode = await timecode(of: asset)
            info.thumbnailJPEG = await thumbnail(of: asset, duration: info.durationSeconds)
        } catch {
            return info
        }
        return info
    }

    private static func codecName(_ code: FourCharCode) -> String {
        let bytes = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        let raw = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch raw.lowercased() {
        case "apch": return "ProRes 422 HQ"
        case "apcn": return "ProRes 422"
        case "apcs": return "ProRes 422 LT"
        case "apco": return "ProRes 422 Proxy"
        case "ap4h": return "ProRes 4444"
        case "ap4x": return "ProRes 4444 XQ"
        case "hvc1", "hev1": return "H.265"
        case "avc1": return "H.264"
        default: return raw.isEmpty ? "video" : raw
        }
    }

    private static func timecode(of asset: AVURLAsset) async -> String? {
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first else { return nil }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading(), let sample = output.copyNextSampleBuffer() else { return nil }
        defer { reader.cancelReading() }
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
              let pointer, length >= 4 else { return nil }
        let raw = pointer.withMemoryRebound(to: UInt8.self, capacity: 4) { bytes in
            (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        }
        let frameDuration = CMTimeCodeFormatDescriptionGetFrameDuration(format)
        guard frameDuration.value > 0 else { return nil }
        let fps = Int((Double(frameDuration.timescale) / Double(frameDuration.value)).rounded())
        guard fps > 0 else { return nil }
        let drop = (CMTimeCodeFormatDescriptionGetTimeCodeFlags(format) & UInt32(kCMTimeCodeFlag_DropFrame)) != 0
        return formatTimecode(frameNumber: Int(raw), fps: fps, dropFrame: drop)
    }

    private static func formatTimecode(frameNumber: Int, fps: Int, dropFrame: Bool) -> String {
        var frames = frameNumber
        if dropFrame && (fps == 30 || fps == 60) {
            let drop = fps == 30 ? 2 : 4
            let framesPer10Minutes = fps * 60 * 10
            let framesPerMinute = fps * 60 - drop
            let tens = frames / framesPer10Minutes
            let remainder = frames % framesPer10Minutes
            frames += drop * 9 * tens
            if remainder >= drop {
                frames += drop * ((remainder - drop) / framesPerMinute)
            }
        }
        let frame = frames % fps
        let seconds = (frames / fps) % 60
        let minutes = (frames / (fps * 60)) % 60
        let hours = frames / (fps * 3600)
        let separator = dropFrame ? ";" : ":"
        return String(format: "%02d:%02d:%02d%@%02d", hours, minutes, seconds, separator, frame)
    }

    private static func thumbnail(of asset: AVURLAsset, duration: Double?) async -> Data? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 270)
        let seconds = min(1.0, max(0, (duration ?? 1) * 0.1))
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        guard let (image, _) = try? await generator.image(at: time) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
