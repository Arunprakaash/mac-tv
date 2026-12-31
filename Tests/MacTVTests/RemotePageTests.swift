import Foundation
import Testing
@testable import MacTV

@Suite struct RemotePageTests {
    @Test func pageIsServedWholeWithItsStylesAndScriptInline() {
        let html = RemotePage.html
        #expect(html.hasPrefix("<!doctype html>"))
        #expect(!html.contains("remote is missing") && !html.contains("page is missing"))
        #expect(!html.contains(#"href="remote.css""#) && !html.contains(#"src="remote.js""#))
        #expect(html.contains("<style>\n:root {") || html.contains("<style>\n  :root {"))
        #expect(html.contains("const $ = s => document.querySelector(s);"))
        #expect(html.hasSuffix("</html>\n"))
    }

    /// The Mac puts its language's text in the page; English pages get nothing extra.
    @Test func translationsArePutInThePageSafely() {
        #expect(!RemotePage.load().contains("window.macTVStrings = "))
        let html = RemotePage.load(strings: ["Done": "完成", "x": "</script><b>"], language: "zh-Hans")
        #expect(html.contains(#"<html lang="zh-Hans">"#))
        #expect(html.contains(#""Done":"完成""#))
        #expect(!html.contains("</script><b>"))
        let strings = html.range(of: "window.macTVStrings = "), script = html.range(of: "const $ = s =>")
        #expect(strings != nil && script != nil && strings!.lowerBound < script!.lowerBound)
    }

    /// Apps on the phone shows the TV's wide tiles, and falls back to the icon where there isn't one.
    @MainActor @Test func phonesGetTheWideTileAndTheIcon() {
        let server = RemoteServer(token: "", onCommand: { _ in }, state: { [:] }, icon: { Data("icon \($0)".utf8) },
                                  tile: { $0 == "netflix" ? Data("tile".utf8) : nil }, routes: { _ in nil })
        let get = { server.respond(to: HTTPRequest(method: "GET", path: $0, query: [:], headers: [:], body: Data())) }
        #expect(get("/tile/netflix").status == "200 OK")
        #expect(get("/tile/netflix").body == Data("tile".utf8))
        #expect(get("/tile/other").status == "404 Not Found")
        #expect(get("/icon/other").body == Data("icon other".utf8))
    }
}
