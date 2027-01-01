import QuartzCore
import Testing
@testable import MacTV

/// The film player's buttons, progress bar and menu, whichever of the remote or the mouse drives them.
@Suite @MainActor struct MoviePlayerControlsTests {
    private final class FakeEngine: PlaybackEngine {
        let layer = CALayer()
        let duration = 100.0
        var currentTime = 20.0
        var isPlaying = true
        let ended = false
        let renderFailure: String? = nil
        let audioOptions = [MediaOption(language: "en", name: nil, detail: nil), MediaOption(language: "fr", name: nil, detail: nil)]
        let subtitleOptions: [MediaOption] = []
        var selectedAudio: Int? = 0
        let selectedSubtitle: Int? = nil
        private(set) var seeks: [Double] = []

        func start(at seconds: Double) { currentTime = seconds }
        func play() { isPlaying = true }
        func pause() { isPlaying = false }
        func seek(to seconds: Double) { seeks.append(seconds); currentTime = seconds }
        func selectAudio(_ index: Int) { selectedAudio = index }
        func selectSubtitle(_ index: Int?) {}
        func subtitle(at seconds: Double) -> String? { nil }
        func stop() { isPlaying = false }
    }

    private let engine = FakeEngine()
    private let player: MoviePlayer

    init() {
        player = MoviePlayer(movie: Movie(path: "/Films/Desert Moon.mp4", title: "Desert Moon", added: .now, size: 1),
                             engine: engine, library: nil)
    }

    @Test func playPauseFollowsEveryPress() {
        player.togglePlayback()
        #expect(!player.playing && !engine.isPlaying)
        #expect(player.pressed == "playpause")
        player.togglePlayback()
        #expect(player.playing && engine.isPlaying)
    }

    @Test func quickSkipsAddUp() {
        for _ in 0..<3 { player.skip(10) }
        player.skip(-10)
        #expect(engine.currentTime == 40)
    }

    @Test func aPressedButtonSpringsBack() async throws {
        player.skip(10)
        #expect(player.pressed == "forward")
        for _ in 0..<100 where player.pressed != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(player.pressed == nil)
    }

    @Test func draggingTheBarJumpsOnceOnRelease() {
        player.scrub(toFraction: 0.3)
        player.scrub(toFraction: 0.8)
        #expect(player.time == 80)
        #expect(engine.seeks.isEmpty)
        player.endScrubbing()
        #expect(engine.seeks == [80])
        #expect(!player.scrubbing)
    }

    @Test func draggingPastTheBarStaysInTheFilm() {
        player.scrub(toFraction: -0.5)
        #expect(player.time == 0)
        player.scrub(toFraction: 1.5)
        #expect(player.time == 100)
    }

    @Test func clickingThePictureClosesTheMenuBeforeItPauses() {
        player.openMenu()
        player.clickPicture()
        #expect(player.menu == nil)
        #expect(player.playing)
        player.clickPicture()
        #expect(!player.playing)
    }
}
