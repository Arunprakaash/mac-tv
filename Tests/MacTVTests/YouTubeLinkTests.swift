import Foundation
import Testing
@testable import MacTV

@Suite @MainActor
struct YouTubeLinkTests {
    @Test
    func parsesOfficialYouTubeFormatsAndTimestamps() throws {
        let watch = try #require(YouTubeLink.parse("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123456&t=1m30s"))
        #expect(watch.videoID == "dQw4w9WgXcQ")
        #expect(watch.playlistID == "PL123456")
        #expect(watch.startSeconds == 90)
        #expect(watch.tvURL.absoluteString == "https://www.youtube.com/tv#/watch?v=dQw4w9WgXcQ&list=PL123456&t=90s")
        #expect(watch.desktopURL.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123456&t=90s")

        let short = try #require(YouTubeLink.parse("https://youtu.be/dQw4w9WgXcQ?t=42"))
        #expect(short.videoID == "dQw4w9WgXcQ")
        #expect(short.startSeconds == 42)

        let shorts = try #require(YouTubeLink.parse("https://m.youtube.com/shorts/dQw4w9WgXcQ"))
        #expect(shorts.videoID == "dQw4w9WgXcQ")
        #expect(shorts.startSeconds == nil)

        let live = try #require(YouTubeLink.parse("https://youtube.com/live/dQw4w9WgXcQ?t=1h2m3s"))
        #expect(live.videoID == "dQw4w9WgXcQ")
        #expect(live.startSeconds == 3723)

        let tvFragment = try #require(YouTubeLink.parse("https://www.youtube.com/tv#/watch?v=dQw4w9WgXcQ&t=15s"))
        #expect(tvFragment.videoID == "dQw4w9WgXcQ")
        #expect(tvFragment.startSeconds == 15)

        let bareID = try #require(YouTubeLink.parse("dQw4w9WgXcQ"))
        #expect(bareID.videoID == "dQw4w9WgXcQ")
        #expect(bareID.tvURL.absoluteString == "https://www.youtube.com/tv#/watch?v=dQw4w9WgXcQ")
    }

    @Test
    func rejectsSpoofedOrInvalidLinks() {
        let bad = [
            "",
            "   ",
            "https://example.com/watch?v=dQw4w9WgXcQ",
            "https://youtube.com.evil.com/watch?v=dQw4w9WgXcQ",
            "https://user:pass@www.youtube.com/watch?v=dQw4w9WgXcQ",
            "javascript:alert(1)",
            "file:///tmp/dQw4w9WgXcQ",
            "https://www.youtube.com/watch?v=short",
            "https://www.youtube.com/watch?v=bad!chars!!",
            "https://www.youtube.com/tv#/browse",
        ]
        for input in bad {
            #expect(YouTubeLink.parse(input) == nil, "Expected rejection for \(input)")
        }
    }

    @Test
    func browserStreamingURLPreservesYouTubeTVVideoAndDropsBrowseRoute() throws {
        let videoTV = URL(string: "https://www.youtube.com/tv#/watch?v=dQw4w9WgXcQ&t=42s")!
        #expect(try BrowserSession.streamingURL(videoTV).absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s")

        let browseTV = URL(string: "https://www.youtube.com/tv#/browse")!
        #expect(try BrowserSession.streamingURL(browseTV).absoluteString == "https://www.youtube.com/")
    }
}
