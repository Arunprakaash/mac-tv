import AVFoundation
import AppKit
import SwiftUI

/// The checks and exports Mac TV runs from Terminal instead of opening its window (CONTRIBUTING.md
/// lists them).
@MainActor
enum CommandLineTools {
    /// The one tool that opens windows of its own, so closing the last of them mustn't quit Mac TV.
    static let braveSelfTest = "--selftest-brave"

    /// Starts the tool that was asked for. False when there wasn't one, and Mac TV opens as usual.
    static func run(_ arguments: LaunchArguments, tv: TVController) -> Bool {
        if let url = arguments.value(after: braveSelfTest).flatMap({ URL(string: $0) }) {
            BraveSessionProbe.start(url)
        } else if arguments.contains("--diagnostics") {
            printDiagnostics(tv)
        } else if arguments.contains("--selftest-drm") {
            DRMSelfTest.start()
        } else if let file = arguments.file(after: "--export-remote") {
            RemoteSnapshot.start(to: file, sheet: arguments.values(after: "--export-remote").dropFirst().first)
        } else if let app = arguments.value(after: "--fullscreen-test").flatMap(NSWorkspace.shared.urlForApplication(withBundleIdentifier:)) {
            testFullScreen(app)
        } else if let file = arguments.file(after: "--movie-probe") {
            let frame = arguments.values(after: "--movie-probe").dropFirst().first
            Task { await probeMovie(file, savingFrameTo: frame.map { URL(fileURLWithPath: $0) }) }
        } else if arguments.contains("--steam-games") {
            printSteamGames()
        } else if case let values = arguments.values(after: "--steam-tile"), values.count >= 2 {
            Task { await exportSteamTile(values[0], to: URL(fileURLWithPath: values[1])) }
        } else if arguments.contains("--seed-steam-shelf") {
            Task { await seedSteamShelf(tv) }
        } else if let folder = arguments.file(after: "--export-tiles") {
            exportTiles(to: folder)
        } else if let folder = arguments.file(after: "--export-sounds") {
            exportSounds(to: folder)
        } else if let folder = arguments.file(after: "--export-home") {
            HomeExport(folder: folder).run()
            exit(0)
        } else {
            return false
        }
        return true
    }

    private static func printDiagnostics(_ tv: TVController) {
        Log.app.notice("Diagnostics report printed")
        print(DiagnosticReport.facts(tv) + "\n\n## Log (this session)\n\n" + DiagnosticReport.sessionLog())
        exit(0)
    }

    /// `--fullscreen-test <bundleID>` opens an app and puts its window in full screen the way a
    /// launched game is, for checking without Steam games.
    private static func testFullScreen(_ app: URL) {
        print("Accessibility allowed:", Accessibility.isAllowed)
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { app, _ in
            guard let pid = app?.processIdentifier else { exit(1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { print("Full screen:", GameWindow.makeFullScreen(pid: pid, on: NSScreen.main)) }
                exit(0)
            }
        }
    }

    // MARK: Movies

    /// `--movie-probe <file> [frame.jpg]` prints what Mac TV makes of a video file: its title,
    /// tracks and whether it plays here, and saves the frame a poster would use.
    private static func probeMovie(_ file: URL, savingFrameTo frameFile: URL?) async {
        let name = MovieName(file.deletingPathExtension().lastPathComponent)
        print("title: \(name.title)  year: \(name.year.map(String.init) ?? "-")  episode: \(name.episode ?? "-")")
        if VideoFile.isMatroska(file), let reader = try? MatroskaReader(url: file) { describe(reader) }
        switch await VideoFile.open(file) {
        case .success(let engine):
            print("plays here: \(engine.duration)s, audio \(engine.audioOptions.map(\.title)), subtitles \(engine.subtitleOptions.map(\.title))")
        case .failure(let problem): print("doesn't play here: \(problem)")
        }
        let frame = await VideoFile.frame(of: file, at: MovieLibrary.posterMoment)
        print("frame: \(frame.map { "\($0.width)x\($0.height)" } ?? "none")")
        if let frame, let frameFile {
            try? NSBitmapImageRep(cgImage: frame).jpegData?.write(to: frameFile)
        }
        exit(0)
    }

    private static func describe(_ reader: MatroskaReader) {
        print("duration: \(Double(reader.duration) / 1e9)s  cues: \(reader.cues.count)")
        for track in reader.tracks {
            print("track \(track.number): \(track.kind) \(track.codec) \(track.language) \(track.width)x\(track.height) \(track.sampleRate)Hz \(track.channels)ch")
        }
        var frames: [UInt64: Int] = [:]
        for _ in 0..<500 {
            guard let block = reader.nextBlock() else { break }
            frames[block.track, default: 0] += block.frames.count
        }
        print("first 500 blocks, frames per track: \(frames)")
    }

    // MARK: Steam

    /// `--steam-games` prints the Steam games Mac TV finds (MACTV_STEAM_ROOT points at other Steam files).
    private static func printSteamGames() {
        let games = SteamLibrary.installedGames().map { ["appID": $0.appID, "name": $0.name] }
        if let data = try? JSONSerialization.data(withJSONObject: games, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
        exit(0)
    }

    /// `--steam-tile <appID> <file.png>` renders a game's tile from Steam's artwork.
    private static func exportSteamTile(_ appID: String, to file: URL) async {
        let png = await SteamLibrary.tile(for: appID)
        try? png?.write(to: file)
        print(png == nil ? "No artwork for \(appID)" : "Wrote \(file.path)")
        exit(png == nil ? 1 : 0)
    }

    /// `--seed-steam-shelf` adds a few AAA Steam tiles (artwork only; need not be installed) for Top Shelf checks.
    private static func seedSteamShelf(_ tv: TVController) async {
        await tv.seedSteamShelfSamples()
        let icons = AppFolder.url.appendingPathComponent("Icons", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: icons.path)) ?? []
        let samples = SteamLibrary.shelfArtSamples
        let ready = samples.filter { game in
            tv.services.contains { $0.kind == .steam(appID: game.appID) && names.contains("\($0.id).png") }
        }
        print("Seeded Steam shelf samples: \(ready.count)/\(samples.count) tiles ready.")
        exit(ready.count == samples.count ? 0 : 1)
    }

    // MARK: Exports

    /// `--export-tiles <folder>` writes every dock tile as a PNG, for checking the icon layout.
    private static func exportTiles(to folder: URL) {
        for service in AppLibrary().services() {
            try? Icons.tile(for: service)?.pngData?.write(to: folder.appendingPathComponent("\(service.id).png"))
        }
        exit(0)
    }

    /// `--export-sounds <folder>` writes the interface sounds as WAV files, for listening to.
    private static func exportSounds(to folder: URL) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else { exit(1) }
        for cue in Feedback.Cue.allCases {
            guard let buffer = Feedback.synthesize(cue, format: format),
                  let file = try? AVAudioFile(forWriting: folder.appendingPathComponent("\(cue).wav"), settings: format.settings)
            else { continue }
            try? file.write(from: buffer)
        }
        exit(0)
    }
}

/// `--export-home <folder>` renders the home screen in a few focus states, every Settings page, the
/// add-app sheet, setup and the screen saver, for design checks and to see each language's text fit.
@MainActor
private struct HomeExport {
    let folder: URL
    private static let television = CGSize(width: 1920, height: 1080)
    /// A MacBook's 16:10.
    private static let laptop = CGSize(width: 1920, height: 1200)

    func run() {
        home()
        settings()
        addApp()
        setup()
        save("screensaver") { Screensaver() }
    }

    private func home() {
        let states: [(name: String, focus: TVController.Focus)] = [
            ("dock-netflix", .app(0)), ("dock-prime", .app(2)), ("shelf-netflix", .shelf(0)), ("grid", .app(6)),
        ]
        for (shape, canvas) in [("tv", Self.television), ("mac", Self.laptop)] {
            for (name, focus) in states {
                let tv = TVController()
                if case .shelf = focus { tv.setFocus(.app(0)) }
                tv.setFocus(focus)
                save("\(shape)-\(name)", canvas: canvas) { Wallpaper(); HomeView(tv: tv) }
            }
        }
    }

    private func settings() {
        let pages = SettingsPanel.Section.allCases.filter { !$0.rows.isEmpty }
            .map { (name: "settings-\($0)", panel: SettingsPanel(section: $0, open: true, row: min(1, $0.rows.count - 1))) }
        for (name, panel) in [(name: "settings", panel: SettingsPanel())] + pages {
            let tv = TVController()
            tv.settings = panel
            save(name) { Color(white: 0.15); SettingsSheet(tv: tv, panel: panel) }
        }
    }

    private func addApp() {
        for (name, adder) in [("add-website", AppAdder(tab: .website, row: 1, address: "crunchyroll.co")),
                              ("add-macapp", AppAdder(tab: .macApp, row: 2, query: "", selected: 1))] {
            let tv = TVController()
            tv.adder = adder
            save(name) { Wallpaper(); HomeView(tv: tv); Color.black.opacity(0.55); AddAppSheet(tv: tv, adder: adder) }
        }
    }

    private func setup() {
        for (name, flow) in [("setup-welcome", SetupFlow()), ("setup-apps", SetupFlow(step: .apps, index: 1)),
                             ("setup-remote", SetupFlow(step: .remote)), ("setup-done", SetupFlow(step: .done))] {
            let tv = TVController()
            tv.setup = flow
            save(name) { Wallpaper(); HomeView(tv: tv); Color.black.opacity(0.7); SetupScreen(tv: tv, flow: flow) }
        }
    }

    private func save(_ name: String, canvas: CGSize = television, @ViewBuilder _ content: () -> some View) {
        let renderer = ImageRenderer(content: ZStack(content: content)
            .environment(\.canvasSize, canvas)
            .frame(width: canvas.width, height: canvas.height)
            .environment(\.colorScheme, .dark))
        renderer.scale = 1
        try? renderer.nsImage?.pngData?.write(to: folder.appendingPathComponent("\(name).png"))
    }
}

private extension LaunchArguments {
    func file(after option: String) -> URL? { value(after: option).map { URL(fileURLWithPath: $0) } }
}
