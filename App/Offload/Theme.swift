import SwiftUI
import OffloadCore

enum Theme {
    static let background = Color(red: 0.055, green: 0.063, blue: 0.078)
    static let sidebar = Color(red: 0.078, green: 0.086, blue: 0.105)
    static let card = Color(red: 0.11, green: 0.125, blue: 0.15)
    static let raised = Color(red: 0.15, green: 0.168, blue: 0.20)
    static let line = Color.white.opacity(0.08)
    static let text = Color(red: 0.92, green: 0.94, blue: 0.96)
    static let muted = Color(red: 0.62, green: 0.67, blue: 0.74)
    static let amber = Color(red: 0.95, green: 0.62, blue: 0.16)
    static let green = Color(red: 0.29, green: 0.85, blue: 0.58)
    static let red = Color(red: 1.0, green: 0.38, blue: 0.40)
    static let blue = Color(red: 0.49, green: 0.72, blue: 1.0)
}

struct Panel<Content: View>: View {
    var content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content
            .padding(14)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
    }
}

struct Pill: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16))
            .clipShape(Capsule())
    }
}

struct Meter: View {
    var fraction: Double
    var tint: Color = Theme.amber
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(tint).frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 6)
    }
}

struct EmptyState: View {
    var title: String
    var message: String
    var systemImage: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 28))
                .foregroundStyle(Theme.amber)
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
            Text(message)
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum Format {
    static func bytes(_ value: UInt64) -> String { ByteFormat.string(value) }
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 1 else { return "—" }
        return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
    }
    static func eta(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < 60 * 60 * 48 else { return "—" }
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole)s" }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
    static func phaseColor(_ phase: JobPhase) -> Color {
        switch phase {
        case .completed: return Theme.green
        case .completedWithErrors, .failed: return Theme.red
        case .running: return Theme.amber
        case .paused: return Theme.blue
        case .cancelled: return Theme.muted
        case .queued: return Theme.muted
        }
    }
    static func fileColor(_ phase: FilePhase) -> Color {
        switch phase {
        case .verified: return Theme.green
        case .failed: return Theme.red
        case .partial: return Theme.amber
        case .copying, .verifying: return Theme.blue
        case .pending: return Theme.muted
        }
    }
}
