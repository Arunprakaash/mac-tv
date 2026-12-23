import AppKit
import Testing
import WebKit
@testable import MacTV

@Suite @MainActor struct FullScreenTests {
    /// WebKit ignores a site's full-screen button unless the app allows it (issue #50).
    @Test func sitesCanGoFullScreen() throws {
        let service = try #require(Catalog.services.first { $0.id == "netflix" })
        let web = PlaybackCoordinator().makeWebView(for: service)
        #expect(web.configuration.preferences.isElementFullscreenEnabled)
    }

    /// WebKit swaps a full-screen page for a placeholder, and needs it there to put the page back.
    @Test func thePlayerLeavesWebKitsPlaceholderAlone() {
        let host = WebViewHost.Container(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let page = WKWebView(), closed = WKWebView(), placeholder = NSView()
        host.show([page, closed])
        host.addSubview(placeholder)
        host.show([page])
        #expect(placeholder.superview === host)
        #expect(page.superview === host && closed.superview == nil)
    }

    @Test func fullScreenSettingsStartOffAndAreKept() throws {
        let suite = "full-screen-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: defaults)
        #expect(!preferences.startFullScreen && !preferences.macAppsFullScreen)
        preferences.startFullScreen = true
        preferences.macAppsFullScreen = true
        let again = Preferences(defaults: defaults)
        #expect(again.startFullScreen && again.macAppsFullScreen)
    }

    /// A script app that opens something and quits doesn't bring Mac TV back over it.
    @Test func quickAppsCountAsLaunchers() {
        let opened = Date()
        #expect(TVController.wasOnlyALauncher(openedAt: opened, quitAt: opened + 2))
        #expect(!TVController.wasOnlyALauncher(openedAt: opened, quitAt: opened + 60))
        #expect(!TVController.wasOnlyALauncher(openedAt: nil, quitAt: opened))
    }
}
