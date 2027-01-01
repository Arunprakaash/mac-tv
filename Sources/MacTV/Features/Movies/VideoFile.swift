import AVFoundation
import CoreGraphics

/// Reading a video file on this Mac: Mac TV's own Matroska reader for MKV and WebM, AVFoundation for the
/// rest. The one place that decides between them.
enum VideoFile {
    private static let matroska: Set<String> = ["mkv", "webm"]
    private static let others: Set<String> = ["mp4", "m4v", "mov", "avi", "wmv", "flv", "ts", "m2ts", "mts", "mpg", "mpeg", "3gp"]

    static func isVideo(_ url: URL) -> Bool { others.contains(kind(url)) || isMatroska(url) }
    static func isMatroska(_ url: URL) -> Bool { matroska.contains(kind(url)) }

    private static func kind(_ url: URL) -> String { url.pathExtension.lowercased() }

    @MainActor
    static func open(_ url: URL) async -> Result<PlaybackEngine, PlaybackProblem> {
        guard isMatroska(url) else { return await AVPlayback.open(url).map { $0 } }
        return await Task.detached(priority: .userInitiated) { MatroskaPlayback.open(url) }.value
            .map { MatroskaPlayback($0) }
    }

    /// A picture from partway through, `fraction` being 0 to 1.
    static func frame(of url: URL, at fraction: Double) async -> CGImage? {
        guard isMatroska(url) else { return await AVPlayback.frame(of: url, at: fraction) }
        return await Task.detached(priority: .utility) { MatroskaPlayback.frame(of: url, at: fraction) }.value
    }

    /// Seconds.
    static func duration(of url: URL) async -> Double? {
        if isMatroska(url) {
            return await Task.detached(priority: .utility) {
                (try? MatroskaReader(url: url)).map { Double($0.duration) / 1e9 }
            }.value
        }
        let seconds = (try? await AVURLAsset(url: url).load(.duration))?.seconds ?? 0
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }
}
