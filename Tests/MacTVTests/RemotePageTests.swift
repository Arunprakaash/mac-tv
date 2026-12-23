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
}
