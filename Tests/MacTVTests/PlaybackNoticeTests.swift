import AppKit
import Foundation
import Testing
@testable import MacTV

/// What the phone remote is told when something doesn't play, and what it can do about it.
@Suite @MainActor struct PlaybackNoticeTests {
    @Test func errorsBecomeWhatThePersonCanDoAboutThem() {
        func kind(_ error: Error, running: Bool = true) -> PlaybackNotice.Kind { PlaybackNotice.kind(of: error, playerRunning: running) }
        #expect(kind(IINAPlaybackSession.PlaybackError.unavailable) == .notInstalled)
        #expect(kind(IINAPlaybackSession.PlaybackError.invalidFile) == .missing)
        #expect(kind(IINAPlaybackSession.PlaybackError.noDisplay) == .noDisplay)
        #expect(kind(IINAPlaybackSession.PlaybackError.accessibility) == .permission)
        #expect(kind(BrowserSession.SessionError.permission) == .permission)
        #expect(kind(BrowserSession.SessionError.unavailable) == .closed)
        #expect(kind(BrowserSession.SessionError.noWindow) == .closed)
        #expect(kind(BrowserSession.SessionError.placement) == .placement)
        #expect(kind(BrowserSession.SessionError.focus) == .behind)
        // Anything else is the player's own trouble if it's still open, and it having closed if it isn't.
        #expect(kind(IINAPlaybackSession.PlaybackError.control("x")) == .attention)
        #expect(kind(IINAPlaybackSession.PlaybackError.control("x"), running: false) == .closed)
    }

    @Test func phoneCommandsForMovingAndProblems() throws {
        // As they arrive: a whole number of seconds is a number like any other.
        func command(_ json: [String: Any]) throws -> RemoteCommand? {
            let sent = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: json))
            return RemoteCommand(json: try #require(sent as? [String: Any]))
        }
        if case .seekTo(let seconds)? = try command(["a": "seekto", "t": 1894.5]) { #expect(seconds == 1894.5) } else { Issue.record("seekto") }
        if case .seekTo(let seconds)? = try command(["a": "seekto", "t": 60]) { #expect(seconds == 60) } else { Issue.record("seekto with a whole number") }
        #expect(try command(["a": "seekto"]) == nil)
        #expect(try command(["a": "seekto", "t": -1]) == nil)
        #expect(try command(["a": "seekto", "t": "60"]) == nil)
        if case .retryPlayback? = try command(["a": "retryplayback"]) {} else { Issue.record("retryplayback") }
        if case .dismissNotice? = try command(["a": "dismissnotice"]) {} else { Issue.record("dismissnotice") }
    }

    /// Guests can move in the movie, but aren't told its name or picture, and can't act on a problem.
    @Test func guestsSeeThatSomethingIsWrongButNotWhatWith() throws {
        try withFolder { folder in
            let store = PairingStore(folder: folder)
            let guest = try store.issue(name: "Guest", guest: true)
            let owner = try store.issue(name: "Owner", guest: false)
            var commands = 0
            let server = RemoteServer(token: "", onCommand: { _ in commands += 1 }, state: {
                ["artwork": true, "opening": ["id": "movies", "name": "Private"],
                 "notice": ["kind": "missing", "title": "Private", "app": "", "player": "IINA", "message": "Private.mkv is gone"]]
            }, icon: { _ in nil }, routes: { _ in nil }, pairing: store)
            @MainActor func state(_ token: String) throws -> [String: Any] {
                let reply = server.respond(to: HTTPRequest(method: "GET", path: "/state", query: [:], headers: ["x-couch-key": token], body: Data()))
                return try #require(try JSONSerialization.jsonObject(with: reply.body) as? [String: Any])
            }
            let seen = try state(guest)
            #expect(seen["artwork"] == nil)
            #expect((seen["opening"] as? [String: String])?["name"] == "Movie")
            let notice = try #require(seen["notice"] as? [String: String])
            #expect(notice["kind"] == "missing" && notice["title"] == "Movie" && notice["message"] == nil)
            #expect(!String(describing: seen).contains("Private"))
            #expect((try state(owner)["notice"] as? [String: String])?["title"] == "Private")

            @MainActor func send(_ body: [String: Any], _ token: String) throws -> String {
                server.respond(to: HTTPRequest(method: "POST", path: "/cmd", query: [:], headers: ["x-couch-key": token],
                                               body: try JSONSerialization.data(withJSONObject: body))).status
            }
            #expect(try send(["a": "seekto", "t": 60], guest) == "200 OK")
            #expect(try send(["a": "retryplayback"], guest) == "403 Forbidden")
            #expect(try send(["a": "dismissnotice"], guest) == "403 Forbidden")
            #expect(commands == 1)
            #expect(try send(["a": "retryplayback"], owner) == "200 OK")
        }
    }

    /// With no TV connected the movie doesn't start; the phone hears why, until it's closed there.
    @Test func aProblemStaysForThePhoneUntilItIsClosed() throws {
        _ = NSApplication.shared
        try withFolder { folder in
            let tv = TVController(library: AppLibrary(folder: folder))
            let movie = Movie(path: folder.appendingPathComponent("Desert Moon.mkv").path, title: "Desert Moon", added: .now, size: 1)
            #expect(tv.remoteCoordinator.remoteState()["notice"] == nil)
            #expect(!tv.playbackCoordinator.playInIINA(movie, screen: nil))
            let notice = try #require(tv.remoteCoordinator.remoteState()["notice"] as? [String: String])
            #expect(notice["kind"] == "noDisplay" && notice["player"] == "IINA" && notice["app"] == "")
            #expect(notice["title"] == movie.displayTitle)
            #expect(tv.playbackCoordinator.noticeMovie == movie)
            tv.handle(.dismissNotice, from: .remote)
            #expect(tv.remoteCoordinator.remoteState()["notice"] == nil)
            #expect(tv.playbackCoordinator.noticeMovie == nil)
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mactv-notice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
}
