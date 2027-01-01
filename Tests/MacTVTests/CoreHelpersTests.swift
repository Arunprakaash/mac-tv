import Foundation
import Testing
@testable import MacTV

struct CoreHelpersTests {
    @Test func launchOptionsStopAtTheNextOne() {
        let arguments = LaunchArguments(["MacTV", "--movie-probe", "film.mkv", "-AppleLanguages", "(zh-Hans)", "--setup"])
        #expect(arguments.values(after: "--movie-probe") == ["film.mkv"])
        #expect(arguments.value(after: "--setup") == nil)
        #expect(arguments.contains("--setup"))
        #expect(arguments.value(after: "--export-home") == nil)
    }

    @Test func videoFilesAreKnownByTheirKind() {
        let file = { URL(fileURLWithPath: "/Movies/\($0 as String)") }
        #expect(VideoFile.isMatroska(file("Film.MKV")))
        #expect(VideoFile.isVideo(file("Film.webm")))
        #expect(VideoFile.isVideo(file("Film.mp4")))
        #expect(!VideoFile.isMatroska(file("Film.mp4")))
        #expect(!VideoFile.isVideo(file("Film.srt")))
    }

    @Test @MainActor func browsersGetTabWhereAppsGetArrows() {
        #expect(RemoteCommand.move(.down).keyCode == KeyCode.down)
        #expect(BrowserSession.keyStroke(for: .move(.down))?.code == KeyCode.tab)
        #expect(BrowserSession.keyStroke(for: .move(.left))?.code == KeyCode.left)
        #expect(BrowserSession.keyStroke(for: .select)?.code == KeyCode.enter)
        #expect(BrowserSession.keyStroke(for: .mute) == nil)
    }

    @Test @MainActor func flippingAFrameTwiceGivesItBack() {
        let frame = CGRect(x: 40, y: 120, width: 800, height: 450)
        #expect(frame.flippedOnScreen.flippedOnScreen == frame)
    }
}
