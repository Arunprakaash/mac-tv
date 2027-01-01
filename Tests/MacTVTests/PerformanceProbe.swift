import AppKit
import SwiftUI
import Testing
@testable import MacTV

/// Measures what the real home screen costs the main thread. It's slow and its numbers depend on the
/// Mac, so it only runs when asked: `MACTV_PERF=1 swift test -c release --filter PerformanceProbe`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MACTV_PERF"] == "1"))
@MainActor
struct PerformanceProbe {
    /// The main thread's own CPU time, which other work on the Mac doesn't change.
    fileprivate static func cpuMilliseconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
    }

    /// CPU used on the main thread while `action` runs and the screen settles for `seconds`.
    private func cost(settling seconds: Double = 0.45, _ action: () -> Void = {}) -> Double {
        let start = Self.cpuMilliseconds()
        action()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        return Self.cpuMilliseconds() - start
    }

    private func report(_ name: String, _ costs: [Double]) {
        let sorted = costs.sorted()
        print("PERF \(name): median \(Self.text(sorted[sorted.count / 2])) ms, worst \(Self.text(sorted.last ?? 0)) ms")
    }

    /// An animation's typical frame, and its longest: the one a viewer could notice. A test's run loop
    /// isn't paced by the display, so it draws as many frames as it can and their total says nothing.
    private func reportFrames(_ name: String, in host: FrameCountingHost, _ actions: [() -> Void]) {
        var typical: [Double] = [], longest: [Double] = []
        for action in actions {
            host.frames = []
            let start = Self.cpuMilliseconds()
            action()
            let handling = Self.cpuMilliseconds() - start
            _ = cost()
            let frames = host.frames.sorted()
            typical.append(frames.isEmpty ? 0 : frames[frames.count / 2])
            longest.append(handling + (frames.last ?? 0))
        }
        report("\(name), a frame", typical)
        report("\(name), press to first frame", longest)
    }

    private static func text(_ value: Double) -> String { String(format: "%.2f", value) }

    private final class FrameCountingHost: NSHostingView<RootView> {
        /// What each frame's update cost, in milliseconds.
        var frames: [Double] = []

        override func layout() {
            let start = PerformanceProbe.cpuMilliseconds()
            super.layout()
            frames.append(PerformanceProbe.cpuMilliseconds() - start)
        }
    }

    @Test func homeScreen() throws {
        _ = NSApplication.shared
        AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mactv-perf-\(UUID().uuidString)")
        let suite = "mactv-perf-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let tv = TVController(library: AppLibrary(folder: folder),
                              services: AppServices(preferences: Preferences(defaults: defaults)))
        // On screen, so the display paces its animations as it does for real; see-through and out of the way.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1920, height: 1080),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0.02
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let host = FrameCountingHost(rootView: RootView(tv: tv))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        _ = cost(settling: 2)
        print("PERF apps on Home: \(tv.services.count)")

        // Once round first, so pictures being read for the first time don't count.
        let across: [RemoteCommand.Direction] = [.right, .right, .right, .right, .left, .left, .left, .left]
        for direction in across { _ = cost { tv.handle(.move(direction)) } }
        reportFrames("move along the dock", in: host, across.map { direction in { tv.handle(.move(direction)) } })
        let down: [RemoteCommand.Direction] = [.down, .up, .down, .up, .down, .up]
        reportFrames("move between rows", in: host, down.map { direction in { tv.handle(.move(direction)) } })

        // Changes no one on the home screen shows, once the last move has settled.
        _ = cost(settling: 1)
        report("volume read again", (0..<8).map { _ in cost(settling: 0.15) { tv.audioCoordinator.refreshVolume() } })
        report("setting not shown here", (0..<8).map { i in cost(settling: 0.15) { tv.preferences.saverClock = i % 2 == 0 } })
        report("idle second", (0..<4).map { _ in cost(settling: 1) })

        tv.openSettings()
        _ = cost(settling: 1)
        reportFrames("move in Settings", in: host, (0..<8).map { i in { tv.handle(.move(i % 2 == 0 ? .down : .up)) } })
        tv.handle(.back)
        tv.controlCenter = nil
        tv.openOrganizer()
        _ = cost(settling: 1)
        reportFrames("move in Arrange Apps", in: host, (0..<8).map { i in { tv.handle(.move(i % 2 == 0 ? .down : .up)) } })
    }
}
