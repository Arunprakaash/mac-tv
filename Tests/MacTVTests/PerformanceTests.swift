import Foundation
import Testing
@testable import MacTV

@Suite @MainActor
struct PerformanceTests {
    init() { AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) } }

    @Test
    func pointerTiltDoesNotRedrawTheWholeTV() {
        let folder = TestFolder.path()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tv = TVController(library: AppLibrary(folder: folder))
        tv.hover(0, tilt: .zero)

        // What the home screen reads, and what only its tiles read.
        let home = ChangeCounter { _ = (tv.focus, tv.services, tv.shelfAppIndex, tv.sheets, tv.mode) }
        let tiles = ChangeCounter { _ = tv.pointerTilt.value }
        for step in 1...20 { tv.hover(0, tilt: CGSize(width: Double(step) / 50, height: 0)) }

        #expect(home.changes == 0)
        #expect(tiles.changes == 20)
        #expect(tv.tilt.width == 0.4)
    }

    @Test
    func coreAudioVolumeIsAPercentage() {
        // Read-only: build machines may have no output, and HDMI outputs report no level.
        if let level = SystemControl.volume().level { #expect((0...100).contains(level)) }
    }
}
