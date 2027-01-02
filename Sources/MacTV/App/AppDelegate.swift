import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let tv = TVController()
    var window: NSWindow!
    var server: RemoteServer?
    var tvMode: TVMode?
    private lazy var menuBarExtra = MenuBarExtra(tv: tv)
    private lazy var launcherInput = LauncherInput(tv: tv)

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLineTools.run(.current, tv: tv) { return }

        NSApp.mainMenu = MainMenu.make()
        tv.showAppIcon()

        window = Self.makeWindow()
        window.contentView = NSHostingView(rootView: RootView(tv: tv))
        tv.window = window
        if !window.setFrameUsingName("MacTVWindow") { placeOnTV() }
        window.setFrameAutosaveName("MacTVWindow")
        window.makeKeyAndOrderFront(nil)
        tv.bringToFront()
        tvMode = TVMode(window: window, tv: tv, preferences: tv.preferences)
        tvMode?.start()

        startRemoteServer()
        menuBarExtra.start()
        launcherInput.start(in: window)
        tv.startPowerManagement()
        tv.startCasting()
        tv.startControllers()
        tv.topShelf.start()
        tv.ensureSteamHeroes()
        tv.ensureMacAppIcons()
        observeMac()

        _ = DiagnosticReport.launched
        Log.app.notice("Mac TV \(Updater.currentVersion, privacy: .public) started on macOS \(ProcessInfo.processInfo.operatingSystemVersionString, privacy: .public)")

        // Usage analytics sends nothing unless the user has said yes (Analytics.swift).
        Analytics.start(context: tv.analyticsContext)
        tv.updater.onAvailable = { [weak self] version in
            self?.tv.showToast(String(localized: "Mac TV \(version) is available in Settings › About"))
        }
        tv.updater.isIdle = { [weak self] in self?.tv.idleForUpdate ?? false }
        tv.updater.start()
        tv.networkShares.start()
        let arguments = LaunchArguments.current
        // `--open-website <url>` opens a page in the website player at launch, for testing.
        if let url = arguments.value(after: "--open-website").flatMap(WebsiteAddress.url(from:)) {
            tv.open(Service(id: "browser-session", name: url.host ?? "Website", kind: .web(url)))
            return
        }
        // `--setup` shows first-run setup again.
        if tv.needsSetup || arguments.contains("--setup") {
            tv.startSetup()
            return
        } else if Analytics.available, Analytics.consent == .unasked {
            // An install from before the question: ask it once.
            tv.askAboutAnalytics()
        } else if tv.profiles.all.count > 1 {
            tv.openProfiles()
        }
        if tv.updater.takeAutomaticRestart() {
            // Updated while nobody was watching: go back to the screen saver, not the pairing code.
            tv.showScreensaver()
        } else {
            tv.offerStartupPairing()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !LaunchArguments.current.contains(CommandLineTools.braveSelfTest)
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
        tv.stopCasting()
        tv.closeExternalBrowser()
        tv.closeIINAPlayback(terminating: true)
        tv.stopPowerManagement()
    }

    private static func makeWindow() -> NSWindow {
        // A normal window; the green button or ⌃⌘F takes it full screen.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Mac TV"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: 640, height: 360)
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        return window
    }

    private func observeMac() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displaysSlept),
            name: NSWorkspace.screensDidSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(macWoke),
            name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displaysWoke),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// First launch: a 16:9 window filling most of the TV display.
    private func placeOnTV() {
        let area = NSScreen.tvScreen.visibleFrame
        var size = NSSize(width: area.width * 0.8, height: area.width * 0.8 * 9 / 16)
        if size.height > area.height * 0.85 {
            size = NSSize(width: area.height * 0.85 * 16 / 9, height: area.height * 0.85)
        }
        window.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                               width: size.width, height: size.height), display: true)
    }

    @objc private func displaysSlept() { tv.noteDisplaySleep(true) }
    @objc private func displaysWoke() { tv.noteDisplaySleep(false) }
    /// The network can drop the remote's listener while the Mac sleeps; phones must find it again.
    @objc private func macWoke() {
        server?.ensureListening()
        tv.refreshPower()
        tv.refreshRemoteURL()
        tv.castCoordinator.refreshNetwork()
    }

    @objc private func screensChanged() {
        tvMode?.screensChanged()
        tv.refreshRemoteURL()
        tv.refreshPower()
    }

    private func startRemoteServer() {
        let token = RemoteServer.pairingCode()
        tv.remoteToken = token
        let server = RemoteServer(
            token: token,
            onCommand: { [weak self] in self?.tv.handle($0, from: .remote) },
            state: { [weak self] in self?.tv.remoteState() ?? [:] },
            icon: { [weak self] in self?.tv.iconPNG(for: $0) },
            tile: { [weak self] in self?.tv.tilePNG(for: $0) },
            routes: { [weak self] in self?.tv.handleAppsRequest($0) },
            onGuestCommand: { [weak self] in self?.tv.handleGuestCommand($0) ?? false },
            ownOrigins: { [weak self] in self?.tv.remoteCoordinator.origins ?? [] },
            bonjourServiceType: "_mactv._tcp")
        server.start(ports: RemoteServer.ports(remembering: tv.remoteCoordinator.phonePort), waitForFirst: 10) { [weak self] port in
            self?.tv.remotePort = port
        }
        self.server = server
    }
}
