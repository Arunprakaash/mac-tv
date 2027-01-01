import AppKit
import Foundation
import Testing
@testable import MacTV

/// Views redraw only for state Observation tracks. These cover what Mac TV keeps elsewhere (in
/// UserDefaults, files, caches and the player) and shows on screen.
@Suite @MainActor
struct ObservationTests {
    private let folder = TestFolder.path("observation")

    init() { AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) } }

    private func withTV(_ body: (TVController) throws -> Void) throws {
        let suite = "observation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try body(TVController(library: AppLibrary(folder: folder), browserPreferences: BrowserPreferences(defaults: defaults),
                              services: AppServices(preferences: Preferences(defaults: defaults))))
    }

    @Test func favouritingAnAppRedrawsItsStar() throws {
        try withTV { tv in
            let app = tv.library.add(name: "Example", url: URL(string: "https://example.com"), bundleID: nil)
            let star = ChangeCounter { _ = tv.isPinned(app.id) }
            #expect(tv.library.setPinned(app.id, true))
            #expect(star.changes > 0)
        }
    }

    @Test func aNewIconRedrawsItsTile() throws {
        try withTV { tv in
            let app = tv.library.add(name: "Example", url: URL(string: "https://example.com"), bundleID: nil)
            tv.reloadServices()
            let service = try #require(tv.services.first { $0.id == app.id })
            let tile = ChangeCounter { _ = Icons.tile(for: service) }
            Icons.forget(app.id)
            #expect(tile.changes > 0)
        }
    }

    @Test func newGameArtRedrawsItsShelf() {
        let file = folder.appendingPathComponent("hero.jpg")
        let shelf = ChangeCounter { _ = SteamShelfArt.image(at: file) }
        SteamShelfArt.forget(file)
        #expect(shelf.changes > 0)
    }

    @Test func choosingABrowserRedrawsItsName() throws {
        try withTV { tv in
            tv.browserLookup = { [InstalledBrowser(bundleID: KnownApp.brave.bundleID, name: "Brave")] }
            let name = ChangeCounter { _ = tv.websitePlayerName }
            #expect(tv.setWebsitePlayer("brave"))
            #expect(name.changes > 0)
        }
    }

    @Test func aNewLockPolicyRedrawsWhereItIsShown() throws {
        try withTV { tv in
            tv.displayCoordinator.readScreenLockPolicy = { .off }
            let policy = ChangeCounter { _ = tv.screenLockPolicy }
            tv.displayCoordinator.invalidateSystemCaches()
            #expect(policy.changes > 0)
        }
    }

    @Test func aProfileAddedRedrawsTheList() throws {
        try withTV { tv in
            let list = ChangeCounter { _ = tv.profiles.all }
            _ = tv.profiles.add(named: "Sam")
            #expect(list.changes > 0)
        }
    }

    /// Reading the volume again, or a setting the home screen doesn't show, must leave it alone.
    @Test func unrelatedChangesLeaveTheHomeScreenAlone() throws {
        try withTV { tv in
            let home = ChangeCounter {
                _ = (tv.focus, tv.services, tv.shelfAppIndex, tv.sheets, tv.mode, tv.lidSleepOff, tv.homeLayout, tv.screensaver)
            }
            tv.audioCoordinator.refreshVolume()
            tv.preferences.saverClock.toggle()
            tv.notices.showToast("Hello")
            #expect(home.changes == 0)
        }
    }
}
