import AppKit
import Testing
@testable import MacTV

@Suite @MainActor
struct MenuBarTests {
    init() { AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) } }

    private func withTV(_ body: (TVController, UserDefaults) throws -> Void) throws {
        let suite = "MacTV.MenuBarTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try withFolder { folder in
            var services = AppServices()
            services.preferences = Preferences(defaults: defaults)
            services.showInDock = { _ in }
            try body(TVController(library: AppLibrary(folder: folder), services: services), defaults)
        }
    }

    private func menu(for tv: TVController) -> NSMenu {
        let menu = NSMenu()
        MenuBarExtra(tv: tv).fill(menu)
        return menu
    }

    @Test func theIconIsOffUntilTurnedOnInSettings() throws {
        try withTV { tv, defaults in
            #expect(!tv.preferences.showInMenuBar)
            tv.settings = SettingsPanel(section: .appIcon, open: true, row: 1)
            tv.handleSettings(.select)
            #expect(defaults.bool(forKey: "showInMenuBar"))
            tv.handleSettings(.move(.left))
            #expect(!tv.preferences.showInMenuBar)
        }
    }

    @Test func downFromTheLastIconsReachesTheMenuBarRow() throws {
        try withTV { tv, _ in
            tv.setAppIcon(.goldenHour)
            tv.settings = SettingsPanel(section: .appIcon, open: true)
            tv.handleSettings(.move(.down))
            #expect(tv.settings?.row == 1)
            tv.handleSettings(.move(.up))
            #expect(tv.settings?.row == 0)
            #expect(tv.appIcon == .goldenHour)
        }
    }

    @Test func theMenuShowsHowThingsAre() throws {
        try withTV { tv, _ in
            tv.keepMacAwake = false
            tv.setSleepTimer(minutes: 30)
            defer { tv.setSleepTimer(minutes: 0) }
            let menu = menu(for: tv)
            #expect(menu.item(withTitle: "Keep Mac Awake")?.state == .off)
            #expect(menu.item(withTitle: "Play/Pause") == nil)
            let timer = try #require(menu.item(withTitle: "Sleep Timer")?.submenu)
            #expect(timer.items.filter { $0.state == .on }.map(\.tag) == [30])
        }
    }

    @Test func settingsWaitForSetupAndPlayback() throws {
        try withTV { tv, _ in
            #expect(tv.canOpenSheets)
            #expect(menu(for: tv).item(withTitle: "Settings…")?.isEnabled == true)
            tv.startSetup()
            #expect(!tv.canOpenSheets)
            #expect(menu(for: tv).item(withTitle: "Settings…")?.isEnabled == false)
            tv.openSettingsFromMenu()
            #expect(tv.settings == nil)
        }
    }

    @Test func theIconIsATemplateThatDrawsSomething() throws {
        #expect(MenuBarExtra.icon.isTemplate)
        let bitmap = try #require(MenuBarExtra.icon.bitmap)
        // The remote's body is solid, its button is a hole.
        let scale = CGFloat(bitmap.pixelsWide) / 18
        func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat { bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? -1 }
        #expect(alpha(7, 13.5) > 0.9)
        #expect(alpha(11.45, 4.75) < 0.1)
        #expect(alpha(1, 1) < 0.1)
    }
}
