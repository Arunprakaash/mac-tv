import AppKit
import SwiftUI
import WebKit

/// Manages web player, native movie player, IINA sessions, and external browser playback.
@MainActor
final class PlaybackCoordinator: NSObject, ObservableObject {
    weak var tv: TVController?

    // Web Playback
    @Published private(set) var webPages: [WKWebView] = []
    var webView: WKWebView? { webPages.last }
    private weak var handlingBackIn: WKWebView?
    private var youtubeDialHandlerName: String?

    /// True while the shared launch cover is up for the built-in web player.
    private var webLaunchActive: Bool {
        guard tv?.launchCover != nil, case .player = tv?.mode else { return false }
        return true
    }

    private var webLaunchCanceling: Bool {
        tv?.launchCover?.canceling == true
    }

    // Native Movie Playback
    @Published private(set) var moviePlayer: MoviePlayer?
    @Published private(set) var currentLocalMovie: Movie?
    @Published private(set) var localMoviePlayer = "native"

    // IINA Playback
    @Published private var iinaSession: IINAPlaybackSession?
    @Published private(set) var iinaPlaybackError: String?
    @Published private(set) var iinaPlaybackStatus = ""
    @Published private(set) var iinaOpening = false

    // External Browser: an app-mode window of Brave or another Chromium browser
    @Published private(set) var externalBrowser: BrowserSession?
    @Published private(set) var externalBrowserService: Service?
    @Published private(set) var externalBrowserError: String?
    @Published private(set) var externalBrowserOpening = false

    // What went wrong last, kept for the phone remote, and how to try again
    @Published private(set) var notice: PlaybackNotice?
    /// The movie the notice is about, for its poster on the phone.
    private(set) var noticeMovie: Movie?
    private var retry: (() -> Void)?
    /// A movie that's been chosen but isn't on the TV yet.
    @Published private(set) var openingMovie: Movie?

    private var playbackRequest = UUID()

    private let jellyfin: JellyfinServers

    init(tv: TVController? = nil, jellyfin: JellyfinServers = .shared) {
        self.tv = tv
        self.jellyfin = jellyfin
        super.init()
    }

    var isAnyPlaybackActive: Bool {
        iinaSession != nil || externalBrowser != nil || moviePlayer != nil || webView != nil
    }

    /// An IINA session is open, running or not: remote commands go to it.
    var iinaOpen: Bool {
        iinaSession != nil
    }

    /// IINA was playing for Mac TV and has quit.
    var iinaEnded: Bool {
        iinaSession.map { !$0.isRunning } ?? false
    }

    func resetPlaybackRequest() {
        playbackRequest = UUID()
        openingMovie = nil
    }

    // MARK: - Notices for the phone

    private func note(_ kind: PlaybackNotice.Kind, movie: Movie, player: String = "", message: String = "",
                      retry: @escaping () -> Void) {
        notice = PlaybackNotice(kind: kind, title: movie.displayTitle, player: player, message: message)
        noticeMovie = movie
        self.retry = retry
    }

    private func note(_ error: Error, in browser: BrowserSession) {
        guard let service = externalBrowserService else { return }
        notice = PlaybackNotice(kind: PlaybackNotice.kind(of: error, playerRunning: true), title: service.name, app: service.id,
                                player: browser.name, message: error.localizedDescription)
        noticeMovie = nil
        retry = { [weak self] in self?.retryExternalBrowser() }
    }

    private func note(_ error: Error, inIINA movie: Movie, playerRunning: Bool) {
        note(PlaybackNotice.kind(of: error, playerRunning: playerRunning), movie: movie, player: "IINA",
             message: error.localizedDescription) { [weak self] in
            guard let self else { return }
            self.playInIINA(movie, screen: self.tv?.playbackScreen)
        }
    }

    func clearNotice() {
        notice = nil
        noticeMovie = nil
        retry = nil
    }

    /// The phone's Try again.
    func retryPlayback() {
        let again = retry
        clearNotice()
        again?()
    }

    func clearCurrentLocalMovie() {
        currentLocalMovie = nil
    }

    func stopMoviePlayer() {
        if let player = moviePlayer {
            player.stop()
            moviePlayer = nil
        }
    }

    // MARK: - Web Playback

    func playWeb(_ service: Service, url: URL) {
        var notice = String(localized: "Home on your phone remote, or ⌘⇧H, comes back here")
        switch tv?.browserPreferences.choice(for: tv?.profile.id ?? "") {
        case .brave:
            playInBrowser(BrowserChoice.braveBundleID, name: "Brave", service: service, url: url)
            return
        case .app(let bundleID):
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil {
                playInBrowser(bundleID, name: tv?.websitePlayerName ?? String(localized: "the browser"), service: service, url: url)
                return
            }
            notice = String(localized: "The chosen browser isn't installed, so Mac TV is playing \(service.name)")
        default: break
        }
        let targetURL = service.id == "youtube" ? (tv?.decoratedYouTubeLaunchURL(from: url) ?? url) : url
        playWebEmbedded(service, url: targetURL, notice: notice)
    }

    /// Opens a web service directly in Mac TV's built-in WebView, bypassing external browser choice.
    /// Used by DIAL casting so YouTube's TV interface keeps its `pairingCode` and `additionalDataUrl`.
    func playWebEmbedded(_ service: Service, url: URL,
                         notice: String = String(localized: "Home on your phone remote, or ⌘⇧H, comes back here")) {
        closeIINAPlayback()
        closeExternalBrowser()
        closeWebPlayback()
        stopMoviePlayer()
        playbackRequest = UUID()
        currentLocalMovie = nil
        tv?.playerFailure = nil
        clearNotice()
        let web = makeWebView(for: service)
        webPages = [web]
        web.load(URLRequest(url: url))
        tv?.setMode(.player(service))
        tv?.beginLaunchCover(service)
        tv?.scheduleWebLaunchReveal()
        tv?.clearPointer()
        tv?.displayCoordinator.holdPlaybackKeepAwake(reason: "Watching \(service.name) in Mac TV")
        tv?.bringToFront()
        tv?.showToast(notice)
    }

    /// Retry after a player failure: show the cover again while the page reloads.
    func beginWebStart() {
        guard case .player(let service) = tv?.mode else { return }
        tv?.beginLaunchCover(service)
        tv?.scheduleWebLaunchReveal()
    }

    func markWebContentReady() {
        guard webLaunchActive, !webLaunchCanceling else { return }
        tv?.markLaunchCoverReady()
    }

    func finishWebStart() {
        tv?.finishLaunchCover()
    }

    func closeWebPlayback() {
        var controllers = Set<ObjectIdentifier>()
        for web in webPages {
            let content = web.configuration.userContentController
            if controllers.insert(ObjectIdentifier(content)).inserted {
                content.removeScriptMessageHandler(forName: TypingProbe.messageName)
                if let handlerName = youtubeDialHandlerName {
                    content.removeScriptMessageHandler(forName: handlerName)
                }
            }
            stopPage(web)
        }
        youtubeDialHandlerName = nil
        handlingBackIn = nil
        webPages.removeAll()
        if case .player = tv?.mode { tv?.finishLaunchCover() }
        tv?.displayCoordinator.releasePlaybackKeepAwake()
    }

    private func stopPage(_ web: WKWebView) {
        // Leaving while a site is full screen closes WebKit's full-screen window with the page.
        if web.fullscreenState != .notInFullscreen { web.closeAllMediaPresentations(completionHandler: nil) }
        web.uiDelegate = nil
        web.navigationDelegate = nil
        web.pauseAllMediaPlayback(completionHandler: nil)
        web.stopLoading()
    }

    @discardableResult
    func closeChildPage(_ web: WKWebView) -> Bool {
        guard let index = webPages.firstIndex(where: { $0 === web }), index > 0 else { return false }
        let wasVisible = web === webView
        stopPage(web)
        webPages.remove(at: index)
        if wasVisible {
            tv?.playerFailure = nil
            tv?.setWebTyping(false)
        }
        return true
    }

    func makeWebView(for service: Service) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Each profile's own store keeps its sign-ins between launches.
        if let profile = tv?.profile {
            config.websiteDataStore = profile.websiteDataStore
        }
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        // Off by default in WebKit: without it a site's own full-screen button does nothing.
        config.preferences.isElementFullscreenEnabled = true
        config.userContentController.add(self, name: TypingProbe.messageName)
        if service.id == "youtube", let tv {
            let handlerName = tv.youtubeDialMessageHandlerName
            youtubeDialHandlerName = handlerName
            config.userContentController.add(self, name: handlerName)
            config.userContentController.addUserScript(
                WKUserScript(source: tv.youtubeDialBridgeScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        config.userContentController.addUserScript(
            WKUserScript(source: WebPlayback.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(
            WKUserScript(source: StillMouse.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(
            WKUserScript(source: TypingProbe.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(
            WKUserScript(source: AutoPlay.script(skip: tv?.autoSkip ?? true, next: tv?.autoNext ?? true),
                         injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if service.dpadNavigation {
            config.userContentController.addUserScript(
                WKUserScript(source: SpatialNav.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = service.userAgent
        web.uiDelegate = self
        web.navigationDelegate = self
        web.underPageBackgroundColor = .black
        web.isInspectable = true
        return web
    }

    func runWebPlayback(_ action: String, in web: WKWebView, fallback: Key) {
        Task { @MainActor [weak self, weak web] in
            guard let web else { return }
            do {
                let value = try await web.callAsyncJavaScript("return await window.__macTVPlayback(action)",
                    arguments: ["action": action], contentWorld: .page)
                guard self?.webView === web else { return }
                if value as? String == "none" { self?.sendKey(fallback, to: web) }
                else if value as? String == "unsupported" { self?.tv?.showToast(String(localized: "The website didn't accept this control. Try its on-screen player controls.")) }
            } catch {
                if self?.webView === web { self?.sendKey(fallback, to: web) }
            }
        }
    }

    func sendKey(_ key: Key, to web: WKWebView) {
        // A page in full screen is in WebKit's own window, not Mac TV's.
        guard let window = web.window ?? tv?.window else { return }
        if window.firstResponder !== web { window.makeFirstResponder(web) }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: key.flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: key.chars, charactersIgnoringModifiers: key.chars,
                isARepeat: false, keyCode: key.code)
            else { continue }
            window.sendEvent(event)
        }
    }

    /// Without the macOS pointer: scrolls whatever scrolls under the in-window pointer.
    func scrollPage(_ web: WKWebView, by dy: Double) {
        let point = tv?.pointer ?? CGPoint(x: web.bounds.midX, y: web.bounds.midY)
        let x = Int(point.x), y = Int(web.bounds.height - point.y), amount = Int(dy)
        web.evaluateJavaScript("""
            ((x, y, dy) => {
              for (let el = document.elementFromPoint(x, y); el && el !== document.body; el = el.parentElement) {
                const style = getComputedStyle(el);
                if (/(auto|scroll)/.test(style.overflowY) && el.scrollHeight > el.clientHeight) { el.scrollBy(0, dy); return; }
              }
              window.scrollBy(0, dy);
            })(\(x), \(y), \(amount))
        """)
    }

    func handleInPlayer(_ command: RemoteCommand, service: Service) {
        if tv?.playerFailure != nil {
            if case .back = command, let web = webView, closeChildPage(web) { return }
            tv?.handlePlayerFailure(command)
            return
        }
        // Launch cover is up — Back cancels to home; ignore the rest until the page is in.
        if webLaunchActive {
            if case .back = command { tv?.goHome() }
            return
        }
        guard let web = webView else { return }
        switch command {
        case .move(let direction): sendKey(.direction(direction), to: web)
        case .select: sendKey(.enter, to: web)
        case .back: goBack(in: web, service: service)
        case .playPause:
            runWebPlayback("toggle", in: web, fallback: .space)
        case .seek(let forward):
            if service.id == "netflix" { sendKey(forward ? .right : .left, to: web) }
            else { runWebPlayback(forward ? "forward" : "backward", in: web, fallback: forward ? .right : .left) }
        case .text(let text):
            for character in text {
                sendKey(character == "\n" ? .enter : Key(code: 0, chars: String(character)), to: web)
            }
        case .deleteBackward: sendKey(.delete, to: web)
        case .pointer(let dx, let dy): tv?.movePointer(dx: dx, dy: dy)
        case .click: tv?.clickPointer()
        case .scroll(let dy): scrollPage(web, by: dy)
        case .openInBrowser:
            if let url = web.url {
                tv?.goHome()
                NSWorkspace.shared.open(url)
            }
        default: break
        }
    }

    /// Asks the page to leave full screen, which puts it back in Mac TV's window.
    /// `closeAllMediaPresentations` closes WebKit's window with the page still out of ours: a black
    /// screen. It's only right for a page that's going away (`stopPage`).
    private func leaveSiteFullScreen(_ web: WKWebView) {
        web.evaluateJavaScript("(document.exitFullscreen || document.webkitExitFullscreen).call(document); true")
    }

    private func goBack(in web: WKWebView, service: Service) {
        if web.fullscreenState != .notInFullscreen {
            if web.fullscreenState != .exitingFullscreen { leaveSiteFullScreen(web) }
            return
        }
        if !service.dpadNavigation, webPages.count == 1 {
            sendKey(.escape, to: web)
            return
        }
        guard handlingBackIn !== web else { return }
        handlingBackIn = web
        Task { @MainActor [weak self, weak web] in
            guard let self, let web else { return }
            defer { if self.handlingBackIn === web { self.handlingBackIn = nil } }
            let layer = try? await web.callAsyncJavaScript("""
                const full = document.fullscreenElement || document.webkitFullscreenElement;
                if (full) {
                    await (document.exitFullscreen || document.webkitExitFullscreen).call(document);
                    return "closed";
                }
                const field = document.activeElement;
                if (field && (field.isContentEditable || field.matches('textarea, input:not([type]), input:is([type=text],[type=search],[type=url],[type=email],[type=tel],[type=password],[type=number])'))) {
                    field.blur();
                    return "closed";
                }
                const dialogs = Array.from(document.querySelectorAll('dialog:modal, [role="dialog"][aria-modal="true"], [role="alertdialog"][aria-modal="true"]'));
                const dialog = dialogs.findLast(el => {
                    const style = getComputedStyle(el);
                    return el.getClientRects().length && style.visibility === "visible" && style.opacity !== "0";
                });
                if (dialog?.matches('dialog:modal')) {
                    if (dialog.dispatchEvent(new Event('cancel', { cancelable: true }))) dialog.close();
                    return "closed";
                }
                return dialog ? "escape" : null;
                """, contentWorld: .page) as? String
            guard self.webView === web else { return }
            if layer == "closed" { return }
            // Escape inside the page only: a system Escape key would take Mac TV out of full screen.
            if layer == "escape" { self.sendPageEscape(to: web); return }
            if web.canGoBack { web.goBack() }
            else if !self.closeChildPage(web) { self.tv?.goHome() }
        }
    }

    // MARK: - Native Movies

    func playMovie(_ movie: Movie, from seconds: Double) {
        closeIINAPlayback()
        closeExternalBrowser()
        let request = UUID()
        playbackRequest = request
        currentLocalMovie = movie
        localMoviePlayer = "native"
        clearNotice()
        openingMovie = movie
        Task { @MainActor in
            defer { if playbackRequest == request { openingMovie = nil } }
            let opened: Result<PlaybackEngine, PlaybackProblem>
            var stream: JellyfinServers.Stream?
            if movie.isRemote {
                switch await jellyfin.stream(for: movie) {
                case .success(let found):
                    stream = found
                    opened = await AVPlayback.open(found.url).map { $0 as PlaybackEngine }
                case .failure(let problem):
                    Log.movies.error("Server movie stream unavailable")
                    guard playbackRequest == request else { return }
                    currentLocalMovie = nil
                    note(problem.needsSignIn ? .signIn : .server, movie: movie, message: problem.message) { [weak self] in
                        self?.playMovie(movie, from: seconds)
                    }
                    tv?.showToast(problem.message)
                    return
                }
            } else if ["mkv", "webm"].contains(movie.url.pathExtension.lowercased()) {
                opened = await Task.detached(priority: .userInitiated) { MatroskaPlayback.open(movie.url) }.value
                    .map { MatroskaPlayback($0) as PlaybackEngine }
            } else {
                opened = await AVPlayback.open(movie.url).map { $0 as PlaybackEngine }
            }
            guard playbackRequest == request else {
                if case .success(let engine) = opened { engine.stop() }
                return
            }
            let format = movie.isRemote ? "jellyfin" : movie.url.pathExtension.lowercased()
            switch opened {
            case .success(let engine):
                if let stream { jellyfin.started(stream, movie: movie, at: seconds) }
                Analytics.send(.moviePlayed, ["format": format, "player": engine is AVPlayback ? "system" : "matroska",
                                              "resumed": String(seconds > 0)])
                startMovie(movie, engine: engine, from: seconds)
            case .failure:
                Analytics.send(.moviePlayed, ["format": format, "player": "external"])
                openElsewhere(movie)
            }
        }
    }

    private func startMovie(_ movie: Movie, engine: PlaybackEngine, from seconds: Double) {
        let player = MoviePlayer(movie: movie, engine: engine)
        player.onEnd = { [weak self] in self?.closeMovie() }
        player.onClose = { [weak self] in self?.closeMovie() }
        player.onFailure = { [weak self] _ in
            self?.closeMovie()
            self?.openElsewhere(movie)
        }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            if tv?.movies == nil { tv?.openMoviesBrowserOnly() }
            moviePlayer = player
            tv?.setMode(.movie)
        }
        tv?.displayCoordinator.holdPlaybackKeepAwake(reason: "Watching \(movie.title) in Mac TV")
        tv?.bringToFront()
        player.start(at: seconds)
    }

    func closeMovie() {
        playbackRequest = UUID()
        currentLocalMovie = nil
        if let player = moviePlayer { jellyfin.stopped(player.movie, at: player.engine.currentTime) }
        moviePlayer?.stop()
        if let path = moviePlayer?.movie.path {
            tv?.reconcileMovieBrowserPosition(for: path)
        }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            moviePlayer = nil
            tv?.setMode(.launcher)
        }
        tv?.displayCoordinator.releasePlaybackKeepAwake()
    }

    private func openElsewhere(_ movie: Movie) {
        guard !movie.isRemote else {
            currentLocalMovie = nil
            Log.movies.error("Server movie doesn't play in Mac TV's player")
            let message = String(localized: "Mac TV couldn't play \(movie.title) from \(movie.server ?? String(localized: "the server")).")
            note(.server, movie: movie, message: message) { [weak self] in self?.playMovie(movie, from: 0) }
            tv?.showToast(message)
            return
        }
        let iina = "com.colliderli.iina", vlc = "org.videolan.vlc"
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: iina) != nil,
           playInIINA(movie, screen: tv?.playbackScreen) { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: vlc) {
            NSWorkspace.shared.open([movie.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            clearNotice()
            tv?.setLaunchedAppID(vlc)
            tv?.showToast(String(localized: "Playing \(movie.title) in VLC. Home comes back here."))
        } else {
            // IINA's own reason stands, when it's here and didn't open.
            if notice == nil {
                note(FileManager.default.fileExists(atPath: movie.url.path) ? .unplayable : .missing, movie: movie) { [weak self] in
                    self?.playMovie(movie, from: 0)
                }
            }
            tv?.showToast(String(localized: "Mac TV can't play this file. IINA, free from iina.io, can."))
        }
    }

    func handleInMovie(_ command: RemoteCommand) {
        guard let player = moviePlayer else { return }
        if player.menu != nil {
            switch command {
            case .move(let direction): player.moveInMenu(direction)
            case .select: player.chooseInMenu()
            case .back: player.menu = nil; player.showControls()
            case .playPause: player.togglePlayback()
            default: break
            }
            return
        }
        switch command {
        case .select, .playPause: player.togglePlayback()
        case .move(.left): player.skip(-10)
        case .move(.right): player.skip(10)
        case .seek(let forward): player.skip(forward ? 10 : -10)
        case .move(.down): player.openMenu()
        case .move(.up): player.showControls()
        case .back: closeMovie()
        case .pointer, .click, .scroll: player.showControls()
        default: break
        }
    }

    // MARK: - IINA Playback

    @discardableResult
    func playInIINA(_ movie: Movie, subtitle: URL? = nil, position: Double? = nil, screen: NSScreen?) -> Bool {
        if currentLocalMovie?.path == movie.path, let session = iinaSession, session.isRunning {
            do {
                if let subtitle { try session.loadSubtitle(subtitle) }
                try session.activate()
                return true
            } catch {
                iinaPlaybackError = error.localizedDescription
                note(error, inIINA: movie, playerRunning: true)
                Log.playback.failure("IINA", error)
                tv?.showToast(error.localizedDescription)
                return false
            }
        }
        guard let screen else {
            note(IINAPlaybackSession.PlaybackError.noDisplay, inIINA: movie, playerRunning: false)
            tv?.showToast(String(localized: "Connect the display for movie playback."))
            return false
        }
        let pos = position ?? (moviePlayer?.movie.path == movie.path ? moviePlayer?.time : nil)
        var launched: IINAPlaybackSession?
        do {
            let session = try IINAPlaybackSession()
            launched = session
            tv?.goHome()
            clearNotice()
            iinaSession = session
            iinaOpening = true
            currentLocalMovie = movie
            localMoviePlayer = "iina"
            tv?.setLaunchedAppID("com.colliderli.iina")
            iinaPlaybackStatus = String(localized: "Opening IINA on \(screen.localizedName)…")
            session.onError = { [weak self, weak session] error in
                guard let self, let session, self.iinaSession === session else { return }
                self.iinaPlaybackError = error.localizedDescription + (session.isRunning ? "" : String(localized: " Select the movie again in Files."))
                Log.playback.failure("IINA", error)
                self.iinaPlaybackStatus = String(localized: "IINA needs attention")
                self.iinaOpening = false
                self.note(error, inIINA: movie, playerRunning: session.isRunning)
                if !session.isRunning { self.tv?.displayCoordinator.releasePlaybackKeepAwake() }
                self.tv?.showToast(error.localizedDescription)
            }
            session.onReady = { [weak self, weak session] in
                guard let self, let session, self.iinaSession === session else { return }
                self.iinaPlaybackError = nil
                self.iinaOpening = false
                self.iinaPlaybackStatus = String(localized: "IINA on \(screen.localizedName)")
            }
            try session.launch(file: movie.url, subtitle: subtitle, position: pos, screen: screen)
            tv?.displayCoordinator.holdPlaybackKeepAwake(reason: "Watching a movie in IINA")
            return true
        } catch {
            launched?.close()
            iinaSession = nil
            iinaOpening = false
            currentLocalMovie = nil
            note(error, inIINA: movie, playerRunning: false)
            iinaPlaybackError = error.localizedDescription
            Log.playback.failure("IINA", error)
            tv?.showToast(error.localizedDescription)
            return false
        }
    }

    func closeIINAPlayback(terminating: Bool = false) {
        let previous = iinaSession
        iinaSession = nil
        iinaOpening = false
        iinaPlaybackError = nil
        iinaPlaybackStatus = ""
        previous?.close(immediate: terminating)
    }

    func handleIINACommand(_ command: RemoteCommand) {
        _ = iinaSession?.handle(command)
    }

    func activateIINA() {
        guard let session = iinaSession else { return }
        do { try session.activate() }
        catch {
            iinaPlaybackError = error.localizedDescription
            if let movie = currentLocalMovie { note(error, inIINA: movie, playerRunning: session.isRunning) }
            Log.playback.failure("IINA", error)
            tv?.showToast(error.localizedDescription)
        }
    }

    func searchIINASubtitles() -> Bool {
        guard AXIsProcessTrusted() else {
            tv?.showToast(String(localized: "Allow Mac TV in Accessibility settings to control IINA.")); return false
        }
        guard let expected = currentLocalMovie?.path else { return false }
        Task { @MainActor [weak self] in
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.currentLocalMovie?.path == expected else { return }
                let target: NSRunningApplication?
                if let session = self.iinaSession { target = session.application }
                else { target = NSRunningApplication.runningApplications(withBundleIdentifier: "com.colliderli.iina").first }
                guard let running = target else { continue }
                running.activate(options: [])
                let element = AXUIElementCreateApplication(running.processIdentifier)
                var bar: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXMenuBarAttribute as CFString, &bar) == .success,
                      let bar else { continue }
                if self.pressIINASubtitleSearch(unsafeBitCast(bar, to: AXUIElement.self), depth: 0) { return }
            }
            self?.tv?.showToast(String(localized: "IINA search wasn't available. Use the phone's subtitle upload or web search."))
        }
        return true
    }

    private func pressIINASubtitleSearch(_ element: AXUIElement, depth: Int) -> Bool {
        guard depth < 6 else { return false }
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
        let name = (title as? String ?? "").lowercased()
        if name.contains("online") && name.contains("subtitle") && (name.contains("find") || name.contains("search")) {
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        for child in children as? [AXUIElement] ?? [] {
            if pressIINASubtitleSearch(child, depth: depth + 1) { return true }
        }
        return false
    }

    // MARK: - External Browser

    /// Plays the site in the chosen browser's app-mode window, placed on the TV like Mac TV's own player.
    func playInBrowser(_ bundleID: String, name: String, service: Service, url: URL) {
        closeExternalBrowser()
        closeWebPlayback()
        currentLocalMovie = nil
        tv?.playerFailure = nil
        moviePlayer?.stop()
        moviePlayer = nil
        tv?.setLaunchedAppID(nil)
        let session = BrowserSession(bundleID: bundleID, name: name)
        // Closing the window or quitting the browser comes back to Mac TV's home screen, like leaving the built-in player.
        session.onClose = { [weak self, weak session] in
            Log.playback.notice("\(name, privacy: .public) window closed outside Mac TV")
            guard let self, let session, self.externalBrowser === session else { return }
            self.tv?.goHome()
        }
        externalBrowser = session
        tv?.browserFocus = 0
        externalBrowserService = service
        clearNotice()
        tv?.setMode(.player(service))
        tv?.beginExternalLaunchCover(service)
        tv?.displayCoordinator.holdPlaybackKeepAwake(reason: "Watching \(service.name) in \(name)")
        openExternalBrowser(session, url: url)
    }

    func retryExternalBrowser() {
        guard !externalBrowserOpening, let browser = externalBrowser,
              let service = externalBrowserService, case .web(let url) = service.kind else { return }
        playInBrowser(browser.bundleID, name: browser.name, service: service, url: url)
    }

    private func openExternalBrowser(_ session: BrowserSession, url: URL) {
        let request = UUID()
        playbackRequest = request
        externalBrowserError = nil
        externalBrowserOpening = true
        Task { @MainActor [weak self] in
            do {
                try await session.open(url)
                guard let self, self.playbackRequest == request, self.externalBrowser === session else {
                    try? session.close(); return
                }
                if let screen = self.tv?.playbackScreen {
                    try await session.fit(to: screen)
                }
                guard self.playbackRequest == request, self.externalBrowser === session else {
                    try? session.close(); return
                }
                try session.activate()
                self.externalBrowserOpening = false
                // Cover stays up until the browser window is placed and fullscreen — then hand off.
                if let pid = session.processIdentifier {
                    self.tv?.completeExternalBrowserLaunch(pid: pid, bundleID: session.bundleID)
                } else {
                    self.tv?.markLaunchCoverReady()
                }
            } catch {
                guard let self, self.playbackRequest == request, self.externalBrowser === session else { return }
                self.externalBrowserOpening = false
                self.tv?.displayCoordinator.releasePlaybackKeepAwake()
                self.externalBrowserError = error.localizedDescription
                self.note(error, in: session)
                Log.playback.failure("Browser", error)
                self.tv?.finishLaunchCover()
                self.tv?.bringToFront()
            }
        }
    }

    func activateExternalBrowser() {
        do {
            try externalBrowser?.activate()
            externalBrowserError = nil
            clearNotice()
        } catch {
            externalBrowserError = error.localizedDescription
            if let browser = externalBrowser { note(error, in: browser) }
            Log.playback.failure("Browser", error)
            tv?.showToast(error.localizedDescription)
        }
    }

    func closeExternalBrowser() {
        let previous = externalBrowser
        externalBrowser = nil
        externalBrowserService = nil
        externalBrowserError = nil
        externalBrowserOpening = false
        do { try previous?.close() }
        catch BrowserSession.SessionError.noWindow {}
        catch BrowserSession.SessionError.unavailable {}
        catch {
            Log.playback.failure("Closing browser window", error)
            tv?.showToast(String(localized: "Could not close Mac TV's \(previous?.name ?? String(localized: "browser")) window. Close it there."))
        }
    }

    func handleExternalBrowserCommand(_ command: RemoteCommand) {
        guard let browser = externalBrowser else { return }
        do { _ = try browser.handle(command) }
        catch {
            externalBrowserError = error.localizedDescription
            note(error, in: browser)
            Log.playback.failure("Browser", error)
            tv?.showToast(error.localizedDescription)
        }
    }
}

// MARK: - WKUIDelegate

extension PlaybackCoordinator: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard webView === self.webView else { return nil }
        // Only web pages become child pages. mailto:, tel:, App Store and app-scheme links would just
        // fail and show the failure panel over the stream. A window opened blank (sign-in flows) has
        // no URL yet.
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? "about"
        guard ["http", "https", "about", "blob"].contains(scheme) else { return nil }
        // At most three pages deep, so a page can't stack up hidden pages (ad loops, pop-unders);
        // past that the link opens in the visible page instead.
        guard webPages.count < 4 else {
            if navigationAction.request.url != nil { webView.load(navigationAction.request) }
            return nil
        }
        let child = WKWebView(frame: webView.bounds, configuration: configuration)
        child.customUserAgent = webView.customUserAgent
        child.uiDelegate = self
        child.navigationDelegate = self
        child.underPageBackgroundColor = .black
        child.isInspectable = webView.isInspectable
        if webView.fullscreenState != .notInFullscreen { leaveSiteFullScreen(webView) }
        webView.pauseAllMediaPlayback(completionHandler: nil)
        tv?.setWebTyping(false)
        tv?.playerFailure = nil
        webPages.append(child)
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        closeChildPage(webView)
    }
}

// MARK: - Typing probe

extension PlaybackCoordinator: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView, message.webView === webView else { return }
        if message.name == TypingProbe.messageName, let flag = message.body as? Bool {
            tv?.setWebTyping(flag)
        } else if let handlerName = youtubeDialHandlerName,
                  message.name == handlerName,
                  // Only YouTube's own page may set the cast device ID.
                  message.frameInfo.isMainFrame,
                  ["www.youtube.com", "youtube.com"].contains(message.frameInfo.securityOrigin.host.lowercased()),
                  let body = message.body as? [String: Any],
                  body["type"] as? String == "deviceId",
                  let id = body["id"] as? String {
            tv?.noteYouTubeDeviceID(id)
        }
    }
}

extension PlaybackCoordinator {
    /// Drop focus from the page's text field so SpatialNav can move to other controls.
    /// When `closeChrome` is set, fire a page-only Escape so Netflix/Prime collapse search —
    /// never an NSEvent Escape, which exits Mac full screen.
    /// Escape for the page's own handlers (closing a dialog), never as a system key event.
    func sendPageEscape(to web: WKWebView) {
        web.evaluateJavaScript("""
            (() => {
              const opts = {key:'Escape',code:'Escape',keyCode:27,which:27,bubbles:true,cancelable:true};
              for (const t of ['keydown','keyup']) (document.activeElement || document.body || document).dispatchEvent(new KeyboardEvent(t, opts));
            })();
            """)
    }

    func blurWebTypingField(closeChrome: Bool = false) {
        let escape = closeChrome ? """
              const opts = {key:'Escape',code:'Escape',keyCode:27,which:27,bubbles:true,cancelable:true};
              for (const t of ['keydown','keyup']) {
                window.dispatchEvent(new KeyboardEvent(t, opts));
                document.dispatchEvent(new KeyboardEvent(t, opts));
                if (document.activeElement) document.activeElement.dispatchEvent(new KeyboardEvent(t, opts));
              }
            """ : ""
        webView?.evaluateJavaScript("""
            (() => {
              const a = document.activeElement;
              if (a && (a.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(a.tagName))) a.blur();
              \(escape)
            })();
            """)
    }
}

// MARK: - WKNavigationDelegate

extension PlaybackCoordinator: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView, (error as NSError).code != NSURLErrorCancelled { finishWebStart() }
        tv?.recordPlayerFailure(webView, error: error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView, (error as NSError).code != NSURLErrorCancelled { finishWebStart() }
        tv?.recordPlayerFailure(webView, error: error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === self.webView { finishWebStart() }
        tv?.recordPlayerFailure(webView)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        tv?.playerFailure = nil
        // Page document is in; Netflix/Prime may still draw tiles. Wait out sibling frames too.
        if webLaunchActive, !webView.isLoading { markWebContentReady() }
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard navigationAction.targetFrame?.isMainFrame ?? true, let host = navigationAction.request.url?.host() else { return .allow }
        let signingIn = host == "accounts.google.com" || host.hasSuffix(".accounts.google.com")
        var usual = UserAgent.safari
        if case .player(let service) = tv?.mode { usual = service.userAgent }
        let wanted = signingIn ? UserAgent.googleSignIn : usual
        if webView.customUserAgent != wanted { webView.customUserAgent = wanted }
        return .allow
    }
}
