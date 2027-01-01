import SwiftUI

struct RootView: View {
    let tv: TVController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Home stays mounted under the launch cover so cancel can reveal it again without rebuilding.
    private var showsHomeCanvas: Bool {
        // Cover draws over BravePlaybackView / player until hand-off.
        if tv.launchCover != nil { return true }
        guard tv.externalBrowser == nil, tv.moviePlayer == nil, tv.movies == nil else { return false }
        if case .player = tv.mode { return false }
        if case .movie = tv.mode { return false }
        return true
    }

    /// Home goes once the launch cover hides it, never before, so the cover opens over it.
    private var homeCoveredByLaunch: Bool {
        guard let cover = tv.launchCover else { return false }
        return !cover.canceling && (cover.covering || cover.ready)
    }

    private var launchCoverActive: Bool {
        tv.launchCover != nil
    }

    /// The Movies browser stays open underneath a film it started, but isn't drawn while the film
    /// plays: it's opaque, so it would cover the player.
    private var showsMoviesScreen: Bool { Self.showsMoviesScreen(tv) }

    static func showsMoviesScreen(_ tv: TVController) -> Bool {
        guard tv.movies != nil else { return false }
        return !(tv.mode == .movie && tv.moviePlayer != nil)
    }

    /// The screen saver covers home and Movies, never something playing or opening.
    private var showsScreensaver: Bool {
        showsHomeCanvas ? !launchCoverActive : showsMoviesScreen
    }

    /// What's drawn under and over the screens, bottom to top. Spelled out so each keeps its place while
    /// it fades away.
    private enum Level: Double {
        case film = -1, screens, screensaver, notices, keyboard
    }

    /// WebView stays hidden until the cover hands off into the page.
    private var webHiddenByLaunch: Bool {
        guard let cover = tv.launchCover, case .player = tv.mode else { return false }
        return cover.canceling || !cover.ready
    }

    var body: some View {
        ZStack {
            if tv.externalBrowser != nil {
                TVCanvas { BravePlaybackView(tv: tv) }.ignoresSafeArea()
            } else if tv.mode == .movie, let player = tv.moviePlayer {
                MoviePlayerView(tv: tv, player: player)
                    .id(ObjectIdentifier(player))
                    .transition(Motion.underneath)
                    .zIndex(Level.film.rawValue)
            } else if case .player = tv.mode, tv.webView != nil {
                WebViewHost(pages: tv.playbackCoordinator.webPages)
                    .opacity(webHiddenByLaunch ? 0 : 1)
                    .animation(Motion.launchExit, value: tv.launchCover?.ready == true)
                    .allowsHitTesting(tv.playerFailure == nil && !launchCoverActive)
                    .accessibilityHidden(tv.playerFailure != nil || launchCoverActive)
                if tv.playerFailure != nil {
                    TVCanvas { PlaybackFailureView(tv: tv) }.ignoresSafeArea()
                }
            }

            if showsHomeCanvas {
                if !homeCoveredByLaunch {
                    Wallpaper().ignoresSafeArea()
                        .behindScreensaver(tv.screensaver)
                }
                TVCanvas {
                    ZStack {
                        HomeView(tv: tv)
                            .opacity(homeCoveredByLaunch ? 0 : 1)
                            .animation(nil, value: homeCoveredByLaunch)
                            .behindScreensaver(tv.screensaver)
                            .allowsHitTesting(tv.activeSheet == nil && !tv.screensaver && !launchCoverActive)
                            .accessibilityHidden(tv.activeSheet != nil || tv.screensaver || launchCoverActive)
                        if let cover = tv.launchCover {
                            LaunchCover(
                                service: cover.service,
                                ready: cover.ready,
                                canceling: cover.canceling,
                                onCovering: { tv.launchCover?.covering = true },
                                onFinished: { tv.finishLaunchCover() },
                                onCancelled: { tv.completeLaunchCoverCancel() }
                            )
                            .allowsHitTesting(false)
                            .accessibilityAddTraits(.updatesFrequently)
                        }
                    }
                }
                .ignoresSafeArea()
                if !launchCoverActive {
                    ModalSheetRouter(tv: tv)
                }
            } else if showsMoviesScreen {
                // Opaque: it fades off a film it starts, and back over it afterwards.
                TVCanvas { MoviesScreen(tv: tv) }
                    .ignoresSafeArea()
                    .allowsHitTesting(tv.activeSheet == nil && !tv.screensaver)
                    .accessibilityHidden(tv.activeSheet != nil || tv.screensaver)
                ModalSheetRouter(tv: tv)
            }

            if tv.screensaver, showsScreensaver {
                TVCanvas { Screensaver() }
                    .ignoresSafeArea()
                    .transition(.opacity.animation(Motion.artwork))
                    .zIndex(Level.screensaver.rawValue)
            }

            NoticesOverlay(notices: tv.notices)
                .zIndex(Level.notices.rawValue)

            // Keep TVCanvas mounted so the slide runs on the dock only — a full-screen
            // `.move(edge: .bottom)` yanks the already-bottom keyboard off in one frame.
            TVCanvas {
                ZStack(alignment: .bottom) {
                    if tv.onScreenKeyboard.isOpen {
                        LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 420)
                            .frame(maxWidth: .infinity)
                            .transition(.opacity)
                        OnScreenKeyboardView(tv: tv, state: tv.onScreenKeyboard)
                            .padding(.bottom, 48)
                            .transition(reduceMotion
                                ? .opacity
                                : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .animation(Motion.appear, value: tv.onScreenKeyboard.isOpen)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .zIndex(Level.keyboard.rawValue)
        }
        .environment(\.colorScheme, .dark)
        .background(Color.black.ignoresSafeArea())
        .animation(Motion.appear, value: showsMoviesScreen)
        .animation(Motion.appear, value: tv.moviePlayer != nil)
        .animation(Motion.artwork, value: tv.screensaver)
    }
}

private extension View {
    /// Stays whole while the screen saver fades in over it and out again, and isn't drawn in between.
    func behindScreensaver(_ active: Bool) -> some View {
        opacity(active ? 0 : 1)
            .animation(active ? Motion.behindArtwork : nil, value: active)
    }
}

/// Draws the open sheets, bottom to top. Only the top one takes the pointer and VoiceOver.
/// Each is given what it shows, so one that's closing keeps it until it's gone.
struct ModalSheetRouter: View {
    let tv: TVController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What's behind the sheet at a place in the stack. It belongs to the place, not the sheet, so it stays
    /// put when one sheet gives way to another, like Settings to Add App.
    private struct Backdrop: Hashable {
        let depth: Int
        let frosted: Bool
    }

    // SwiftUI may reorder views on their way out, which would put a closing sheet behind its own
    // backdrop, so every layer's order is spelled out.
    var body: some View {
        let open = Array(tv.sheets.open.enumerated())
        ZStack {
            ForEach(open.map { Backdrop(depth: $0.offset, frosted: $0.element != .controlCenter) }, id: \.self) { backdrop in
                view(of: backdrop)
                    .transition(Motion.backdrop)
                    .zIndex(Double(backdrop.depth))
            }
            ForEach(open, id: \.element) { depth, layer in
                TVCanvas { sheet(layer) }
                    .ignoresSafeArea()
                    .allowsHitTesting(tv.isTopSheet(layer))
                    .accessibilityHidden(!tv.isTopSheet(layer))
                    .transition(transition(layer))
                    .zIndex(Double(depth) + 0.5)
            }
        }
        .animation(Motion.appear, value: tv.sheets.open)
    }

    /// Control Center is a cluster of glass over the screen, so that only dims; the rest sit on frosted glass.
    @ViewBuilder
    private func view(of backdrop: Backdrop) -> some View {
        if backdrop.frosted {
            SheetBackdrop()
        } else {
            Color.black.opacity(0.3).ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func sheet(_ layer: SheetStack.Layer) -> some View {
        switch layer {
        case .controlCenter: if let panel = tv.controlCenter { ControlCenterView(tv: tv, panel: panel) }
        case .settings: if let panel = tv.settings { SettingsSheet(tv: tv, panel: panel) }
        case .organizer: if let panel = tv.organizer { AppOrganizerSheet(tv: tv, panel: panel) }
        case .pairing: PairSheet(tv: tv)
        case .addApp: if let adder = tv.adder { AddAppSheet(tv: tv, adder: adder) }
        case .topShelfPreferences: if let panel = tv.topShelfPreferences { TopShelfPreferencesSheet(tv: tv, panel: panel) }
        case .playbackCheck: if let check = tv.playbackCheck { PlaybackCheckSheet(tv: tv, check: check) }
        case .audioPicker: if let panel = tv.audioPicker { AudioPickerSheet(tv: tv, panel: panel) }
        case .profilePicker: if let picker = tv.profilePicker { ProfilesScreen(tv: tv, picker: picker) }
        case .setup: if let flow = tv.setup { SetupScreen(tv: tv, flow: flow) }
        }
    }

    /// Control Center opens from its corner; full-screen flows fade; the rest settle in.
    private func transition(_ layer: SheetStack.Layer) -> AnyTransition {
        switch layer {
        case .controlCenter: Motion.controlCenter(reduceMotion: reduceMotion)
        case .profilePicker, .setup: .opacity
        default: Motion.sheet(reduceMotion: reduceMotion)
        }
    }
}
