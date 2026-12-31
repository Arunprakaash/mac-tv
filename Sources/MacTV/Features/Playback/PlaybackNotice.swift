import Foundation

/// Why something isn't playing. The TV says so for a moment; the phone remote keeps it, with a way to
/// fix it, until something else plays, someone goes Home or closes it there.
struct PlaybackNotice: Equatable {
    enum Kind: String {
        /// No player on this Mac opens the file.
        case unplayable
        /// The file is gone, or its disk is.
        case missing
        /// The server couldn't send the movie, or wants its sign-in again.
        case server, signIn
        /// The TV isn't connected.
        case noDisplay
        /// Mac TV may not control the player: Privacy & Security.
        case permission
        /// The player quit, isn't on the TV, isn't in front, or needs a look.
        case closed, placement, behind, attention
        case notInstalled
        /// A streaming page that didn't load.
        case page
    }

    let kind: Kind
    /// The movie or app it's about.
    let title: String
    /// The app's id, for its tile. Nil for a movie.
    var app: String?
    /// The player's name: IINA, or the browser.
    var player = ""
    /// The Mac's own words, for the kinds that need them.
    var message = ""
    let date = Date()

    /// Old news isn't worth a bar on the phone.
    var isCurrent: Bool { Date().timeIntervalSince(date) < 600 }

    static func == (a: Self, b: Self) -> Bool {
        a.kind == b.kind && a.title == b.title && a.app == b.app && a.player == b.player && a.message == b.message
    }

    @MainActor
    static func kind(of error: Error, playerRunning: Bool) -> Kind {
        switch error {
        case IINAPlaybackSession.PlaybackError.unavailable: .notInstalled
        case IINAPlaybackSession.PlaybackError.invalidFile: .missing
        case IINAPlaybackSession.PlaybackError.noDisplay: .noDisplay
        case IINAPlaybackSession.PlaybackError.accessibility, BrowserSession.SessionError.permission: .permission
        case BrowserSession.SessionError.unavailable, BrowserSession.SessionError.noWindow: .closed
        case BrowserSession.SessionError.placement: .placement
        case BrowserSession.SessionError.focus: .behind
        default: playerRunning ? .attention : .closed
        }
    }
}
