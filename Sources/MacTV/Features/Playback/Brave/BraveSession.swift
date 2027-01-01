import AppKit
import ApplicationServices

/// Owns one app-mode window of a Chromium browser: the site with no tabs or toolbar, as an installed web
/// app opens, using that browser's own profile, sign-ins, extensions and ad blocking (Brave's Shields).
/// The window is found, placed and focused through Accessibility; the browser needs no Automation access.
@MainActor
final class BrowserSession {
    enum SessionError: LocalizedError {
        case invalidURL, unavailable, noWindow, permission, placement, focus, closing, eventCreation
        var errorDescription: String? {
            switch self {
            case .invalidURL: return String(localized: "Only HTTP and HTTPS addresses can be opened in a browser.")
            case .unavailable: return String(localized: "The browser is unavailable or has quit.")
            case .noWindow: return String(localized: "Mac TV's browser window is no longer open.")
            case .permission: return String(localized: "Allow Mac TV in Privacy & Security > \(BrowserSession.permissionPane) to open and control the browser window.")
            case .placement: return String(localized: "Could not place the browser window on the selected display. Check \(BrowserSession.permissionPane) in Privacy & Security and try again.")
            case .focus: return String(localized: "Could not bring the browser window to the front. Try again.")
            case .closing: return String(localized: "Could not close Mac TV's browser window.")
            case .eventCreation: return String(localized: "The remote input event could not be created.")
            }
        }
    }

    /// The Privacy & Security pane that grants Accessibility access: renamed in macOS 27 (Golden Gate).
    nonisolated static var permissionPane: String {
        paneName(for: ProcessInfo.processInfo.operatingSystemVersion)
    }

    nonisolated static func paneName(for version: OperatingSystemVersion) -> String {
        version.majorVersion >= 27 ? String(localized: "Device Control and Data Access") : String(localized: "Accessibility")
    }

    struct KeyStroke: Equatable {
        let code: CGKeyCode
        var flags: CGEventFlags = []
    }

    let bundleID: String
    let name: String
    /// PID of the browser process that owns Mac TV's app-mode window, once open.
    var processIdentifier: pid_t? { application?.processIdentifier }
    private var application: NSRunningApplication?
    private var window: AXUIElement?
    private var invalidated = false
    /// Called once when the window goes away without Mac TV closing it: closed in the browser, or the browser quit.
    var onClose: (() -> Void)?
    private var observer: AXObserver?
    /// The observer's callback finds the session through a raw pointer, so the session keeps itself alive
    /// while it's watched and lets go in `stopWatching`.
    private var watchedSelf: Unmanaged<BrowserSession>?
    private var terminationObserver: NSObjectProtocol?

    init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }

    /// YouTube's TV page expects a TV user agent; a browser should use the normal desktop page.
    static func streamingURL(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else { throw SessionError.invalidURL }
        if (host == "youtube.com" || host == "www.youtube.com") &&
            (url.path == "/tv" || url.path.hasPrefix("/tv/")) {
            if let video = YouTubeLink.parse(url) { return video.desktopURL }
            return URL(string: "https://www.youtube.com/")!
        }
        return url
    }

    static func keyStroke(for command: RemoteCommand) -> KeyStroke? {
        switch command {
        // A page's controls are reached with Tab; arrows would scroll it.
        case .move(.up), .previousControl: return KeyStroke(code: KeyCode.tab, flags: .maskShift)
        case .move(.down), .nextControl: return KeyStroke(code: KeyCode.tab)
        case .seek(let forward): return KeyStroke(code: forward ? KeyCode.right : KeyCode.left)
        case .browserFullscreen: return KeyStroke(code: KeyCode.f, flags: [.maskControl, .maskCommand])
        default: return command.keyCode.map { KeyStroke(code: $0) }
        }
    }

    /// Opens the site with `--app`, the way a Chromium browser opens an installed web app. A second launch
    /// hands the flag to the copy that's already running, so the window joins the browser's usual profile.
    func open(_ url: URL) async throws {
        let destination = try Self.streamingURL(url)
        guard !invalidated else { throw CancellationError() }
        if window != nil { throw SessionError.noWindow }
        guard Accessibility.isAllowed else { throw SessionError.permission }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw SessionError.unavailable
        }
        let before = Self.windows(of: bundleID).map(\.window)
        let config = NSWorkspace.OpenConfiguration()
        // Mac TV keeps the launch cover pinned; activate only after fit/fullscreen.
        config.activates = false
        config.createsNewApplicationInstance = true
        config.arguments = ["--app=\(destination.absoluteString)"]
        _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        for _ in 0..<60 {
            guard !invalidated else { throw CancellationError() }
            // Front to back: the app window opens in front of any windows the browser restores.
            if let new = Self.windows(of: bundleID).first(where: { item in !before.contains { CFEqual($0, item.window) } }) {
                application = new.app
                window = new.window
                watch(new.window, of: new.app)
                return
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw SessionError.noWindow
    }

    /// The browser's standard windows, front to back, across its running copies.
    private static func windows(of bundleID: String) -> [(app: NSRunningApplication, window: AXUIElement)] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }.flatMap { app in
            AXUIElementCreateApplication(app.processIdentifier).windows
                .filter { $0.string(kAXSubroleAttribute) == kAXStandardWindowSubrole }
                .map { (app: app, window: $0) }
        }
    }

    /// Places the window on the TV, checks it arrived, then makes it full screen like Mac TV's own player.
    func fit(to screen: NSScreen) async throws {
        guard Accessibility.isAllowed else { throw SessionError.permission }
        guard let app = application, !app.isTerminated, let window else { throw SessionError.unavailable }
        let screenID = screen.displayID
        for _ in 0..<40 {
            guard !invalidated, !app.isTerminated else { throw CancellationError() }
            guard let target = NSScreen.screens.first(where: { $0.displayID == screenID }) else { throw SessionError.placement }
            let area = target.visibleFrame.flippedOnScreen
            if window.move(to: area.origin), window.resize(to: area.size) {
                try await Task.sleep(for: .milliseconds(150))
                guard !invalidated, !app.isTerminated else { throw CancellationError() }
                if let frame = window.frame, frame.origin.isNear(area.origin, within: 12) {
                    // Best effort: a window that can't go full screen still fills the display.
                    window.setFullScreen(true)
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw SessionError.placement
    }

    func activate() throws {
        guard let app = application, !app.isTerminated else { throw SessionError.unavailable }
        guard let window else { throw SessionError.noWindow }
        window.set(kAXMinimizedAttribute, to: false)
        window.perform(kAXRaiseAction)
        window.set(kAXMainAttribute, to: true)
        Accessibility.bringToFront(pid: app.processIdentifier)
        // Bringing an app forward settles within a few frames.
        for _ in 0..<10 {
            let focused = AXUIElementCreateApplication(app.processIdentifier).element(kAXFocusedWindowAttribute)
            if let focused, CFEqual(focused, window) { return }
            usleep(20_000)
        }
        throw SessionError.focus
    }

    /// Watches for the window closing or the browser quitting, so Mac TV can come back in front,
    /// as it does when the built-in player closes.
    private func watch(_ window: AXUIElement, of app: NSRunningApplication) {
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let session = Unmanaged<BrowserSession>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { session.windowWentAway() }
        }
        if AXObserverCreate(app.processIdentifier, callback, &created) == .success, let created {
            let retained = Unmanaged.passRetained(self)
            if AXObserverAddNotification(created, window, kAXUIElementDestroyedNotification as CFString,
                                         retained.toOpaque()) == .success {
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
                observer = created
                watchedSelf = retained
            } else {
                retained.release()
            }
        }
        Log.playback.notice("Watching \(self.name, privacy: .public) window: \(self.observer == nil ? "observer refused" : "observer set", privacy: .public)")
        let pid = app.processIdentifier
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let quit = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard quit?.processIdentifier == pid else { return }
            MainActor.assumeIsolated { self?.windowWentAway() }
        }
    }

    private func stopWatching() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        watchedSelf?.release()
        watchedSelf = nil
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        terminationObserver = nil
    }

    func windowWentAway() {
        guard !invalidated else { return }
        invalidated = true
        window = nil
        application = nil
        stopWatching()
        let handler = onClose
        onClose = nil
        handler?()
    }

    /// Closes only the window this session opened, with its own close button.
    func close() throws {
        invalidated = true
        stopWatching()
        onClose = nil
        guard let window else { return }
        self.window = nil
        guard let app = application, !app.isTerminated else { throw SessionError.unavailable }
        application = nil
        guard let button = window.element(kAXCloseButtonAttribute) else { throw SessionError.noWindow }
        guard button.perform(kAXPressAction) else { throw SessionError.closing }
    }

    /// Returns false for commands managed by Mac TV rather than the browser.
    @discardableResult
    func handle(_ command: RemoteCommand) throws -> Bool {
        guard let app = application, !app.isTerminated, window != nil else { throw SessionError.noWindow }
        guard Accessibility.isAllowed else { throw SessionError.permission }
        if let key = Self.keyStroke(for: command) {
            try activate()
            try postKey(key, to: app.processIdentifier)
            return true
        }
        switch command {
        case .text(let text):
            try activate()
            for character in text {
                var units = Array(String(character).utf16)
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { throw SessionError.eventCreation }
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    event.postToPid(app.processIdentifier)
                }
            }
            return true
        default: return false
        }
    }

    private func postKey(_ key: KeyStroke, to pid: pid_t) throws {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down) else { throw SessionError.eventCreation }
            event.flags = key.flags
            event.postToPid(pid)
        }
    }
}
