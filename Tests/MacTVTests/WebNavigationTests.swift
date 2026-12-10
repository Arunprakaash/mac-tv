import AppKit
import Testing
import WebKit
@testable import MacTV

@Suite @MainActor
struct WebNavigationTests {
    @Test func popupKeepsOpenerAndRestoresPageOnBack() async throws {
        _ = NSApplication.shared
        let coordinator = PlaybackCoordinator()
        let url = try #require(URL(string: "about:blank"))
        let service = Service(id: "web-test", name: "Web test", kind: .web(url))
        let host = WebViewHost.Container(frame: CGRect(x: 0, y: 0, width: 960, height: 640))
        coordinator.playWebEmbedded(service, url: url)
        defer { coordinator.closeWebPlayback() }
        let opener = try #require(coordinator.webView)
        host.show(coordinator.webPages)
        try await waitUntil("opener loaded") { !opener.isLoading }
        opener.loadHTMLString("""
            <button id="opener" style="margin-top:1000px">Open video</button>
            """, baseURL: nil)
        try await waitUntil("opener HTML loaded") { !opener.isLoading }
        _ = try await opener.evaluateJavaScript("""
            const openerButton = document.querySelector('#opener');
            openerButton.scrollIntoView({ behavior: 'instant' });
            openerButton.focus({ preventScroll: true });
            true;
            """)
        let originalScrollY = try await opener.evaluateJavaScript("scrollY") as? Double
        #expect((originalScrollY ?? 0) > 0)
        _ = try await opener.evaluateJavaScript("""
            const child = window.open();
            child.document.write('<title>Video</title><button id="play">Play</button>');
            child.document.close();
            true;
            """)
        let child = try #require(coordinator.webView)
        #expect(child !== opener)
        #expect(coordinator.webPages.count == 2)
        host.show(coordinator.webPages)
        #expect(opener.isHidden && !child.isHidden)
        let hasOpener = try await child.evaluateJavaScript("window.opener !== null") as? Bool
        #expect(hasOpener == true)

        coordinator.handleInPlayer(.back, service: service)
        try await waitUntil("Back restored the opener") { coordinator.webView === opener }
        host.show(coordinator.webPages)
        #expect(!opener.isHidden && child.superview == nil)
        let restoredScrollY = try await opener.evaluateJavaScript("scrollY") as? Double
        let restoredFocus = try await opener.evaluateJavaScript("document.activeElement.id") as? String
        #expect(restoredScrollY == originalScrollY)
        #expect(restoredFocus == "opener")
    }

    @Test func arrowTargetsControlInsteadOfContainerAndSkipsCoveredButtons() async throws {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: SpatialNav.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 640), configuration: config)
        web.loadHTMLString("""
            <style>
              main { position:absolute; inset:0; }
              button, .icon { position:absolute; top:30px; width:50px; height:45px; }
              #first { left:30px; } #covered { left:100px; }
              #cover { position:absolute; inset:25px auto auto 95px; height:55px; width:60px; z-index:1; }
              .icon { top:40px; left:170px; cursor:pointer; } svg { width:20px; height:20px; }
              #second { left:240px; top:45px; }
              #card { left:200px; top:180px; width:320px; height:280px; }
              #nav { left:16px; top:270px; width:128px; height:40px; }
              #license { left:24px; top:312px; width:128px; height:16px; font-size:10px; }
            </style>
            <main tabindex="0">
              <button id="first">First</button><button id="covered">Covered</button><div id="cover"></div>
              <svg class="icon" onclick="window.activated = true"></svg>
              <button id="second">Second</button>
              <button id="card">Video</button><button id="nav">Explore</button><button id="license">License</button>
            </main>
            """, baseURL: nil)
        try await waitUntil("directional navigation page loaded") { !web.isLoading }
        let result = try await web.evaluateJavaScript("""
            const press = key => document.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }));
            press('ArrowRight');
            const first = document.activeElement.id;
            press('ArrowRight');
            press('Enter');
            press('ArrowRight');
            const second = document.activeElement.id;
            press('ArrowDown');
            const card = document.activeElement.id;
            press('ArrowLeft');
            JSON.stringify([first, window.activated === true, second, card, document.activeElement.id]);
            """) as? String
        #expect(result == #"["first",true,"second","card","nav"]"#)
    }

    private func waitUntil(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(condition(), Comment(rawValue: label))
    }
}
