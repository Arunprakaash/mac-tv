import AppIcons
import AppKit
import Testing
@testable import MacTV

@Suite @MainActor
struct AppIconTests {
    /// A Mac TV with its own settings, and a list of the icons it put in the Dock.
    private func withTV(_ body: (TVController, UserDefaults, () -> [AppIcon]) throws -> Void) throws {
        let suite = "MacTV.AppIconTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try withFolder { folder in
            var shown: [AppIcon] = []
            var services = AppServices()
            services.preferences = Preferences(defaults: defaults)
            services.showInDock = { shown.append($0) }
            try body(TVController(library: AppLibrary(folder: folder), services: services), defaults) { shown }
        }
    }

    @Test func everyIconHasItsPicture() throws {
        let folder = TestFolder.project.appendingPathComponent("Assets/AppIcons")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }
        #expect(Set(files) == Set(AppIcon.allCases.map { "\($0.rawValue).png" }))
        for file in files {
            let picture = try #require(NSImage(contentsOf: folder.appendingPathComponent(file))?.representations.first)
            #expect(picture.pixelsWide == 512 && picture.pixelsHigh == 512)
        }
    }

    @Test func anUnknownIconIsTheMainOne() {
        #expect(AppIcon(saved: nil) == .main)
        #expect(AppIcon(saved: "from a newer version") == .main)
        #expect(AppIcon(saved: "late-night") == .lateNight)
    }

    @Test func theMainIconIsLeftToMacOS() {
        #expect(AppIcon.main.dockPicture(in: .main) == nil)
    }

    @Test func choosingAnIconSavesItAndShowsIt() throws {
        try withTV { tv, defaults, shown in
            #expect(tv.appIcon == .main)
            tv.setAppIcon(.velvet)
            #expect(defaults.string(forKey: AppIcon.preferenceKey) == "velvet")
            tv.setAppIcon(.velvet)
            tv.setAppIcon(.main)
            #expect(defaults.string(forKey: AppIcon.preferenceKey) == nil)
            #expect(shown() == [.velvet, .main])
        }
    }

    @Test func theArrowsMoveAroundTheGrid() throws {
        try withTV { tv, _, _ in
            tv.settings = SettingsPanel(section: .appIcon, open: true)
            let moves: [(RemoteCommand.Direction, AppIcon)] = [
                (.left, .clicker), (.up, .clicker), (.right, .mono), (.down, .velvet), (.right, .walnut),
                (.right, .walnut), (.down, .desertMoon), (.right, .desertMoon), (.left, .goldenHour), (.up, .velvet),
            ]
            for (direction, icon) in moves {
                tv.handleSettings(.move(direction))
                #expect(tv.appIcon == icon)
                #expect(tv.settings?.open == true)
            }
            tv.handleSettings(.back)
            #expect(tv.settings?.open == false)
            #expect(tv.appIcon == .velvet)
        }
    }
}
