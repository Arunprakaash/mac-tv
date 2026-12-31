import AppKit
import Network

/// Manages remote server links, pairing tokens, remote state snapshots, and client request routing.
@MainActor
final class RemoteCoordinator: ObservableObject {
    weak var tv: TVController?

    @Published private(set) var remoteGuestToken = ""
    @Published private(set) var remoteGuestLinks: [RemoteLink] = []
    @Published private(set) var remoteLinks: [RemoteLink] = []
    var remoteToken = ""
    @Published var pairingGuest = false

    var remotePort: UInt16 = 0 {
        didSet {
            refreshRemoteURL()
            watchNetwork()
        }
    }

    /// The links change only when the network does or the pairing code rotates, so Mac TV waits
    /// for those instead of checking every few seconds.
    private var pathMonitor: NWPathMonitor?
    /// Every address a phone can reach this Mac at, for the phone to move between and for the server's
    /// cross-origin checks.
    private(set) var origins: [String] = []
    /// The address a phone should save the remote at: the Mac's name, which keeps working when its IP
    /// changes. Nil off the home network.
    private(set) var homeOrigin: String?
    private var codeTimer: Timer?
    private var startupPairingPending = false
    private var startupPairingVisible = false
    private var phoneConnectedThisLaunch = false

    var phonePaired: Bool {
        get { UserDefaults.standard.bool(forKey: "phonePaired") }
        set { UserDefaults.standard.set(newValue, forKey: "phonePaired") }
    }

    /// The port paired phones last reached the remote on. Their saved remotes only work there, so
    /// it's the port Mac TV listens on first next time.
    var phonePort: Int {
        get { UserDefaults.standard.integer(forKey: "remotePort") }
        set { UserDefaults.standard.set(newValue, forKey: "remotePort") }
    }

    init(tv: TVController? = nil) {
        self.tv = tv
    }

    private func watchNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            // Addresses settle a moment after the path changes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated { self?.refreshRemoteURL() }
            }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
    }

    func refreshRemoteURL() {
        guard remotePort != 0 else { return }
        let code = RemoteServer.pairingCode()
        let guestCode = RemoteServer.guestPairingCode()
        codeTimer?.invalidate()
        codeTimer = Timer.scheduledTimer(withTimeInterval: max(1, RemoteServer.pairingCodeExpires.timeIntervalSinceNow + 0.5),
                                         repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshRemoteURL() }
        }
        let codeChanged = code != remoteToken || guestCode != remoteGuestToken
        remoteToken = code
        remoteGuestToken = guestCode
        let ip = LAN.ipv4(), tailscale = LAN.tailscaleIPv4(), name = ip == nil ? nil : LAN.bonjourName()
        // On the home network the QR code uses the Mac's name, which survives the IP changing while it
        // sleeps; the IP is shown to type instead. Tailscale addresses don't change.
        var found: [(label: String, address: String, fallback: String?)] = []
        if let ip { found.append((String(localized: "Same Wi-Fi"), "http://\(name ?? ip):\(remotePort)", name == nil ? nil : "\(ip):\(remotePort)")) }
        if let tailscale { found.append(("Tailscale", "http://\(tailscale):\(remotePort)", nil)) }
        origins = ([name, ip, tailscale].compactMap { $0 }).map { "http://\($0):\(remotePort)" }
        homeOrigin = name.map { "http://\($0):\(remotePort)" }
        guard codeChanged || found.map(\.address) != remoteLinks.map(\.address)
            || found.map(\.fallback) != remoteLinks.map(\.fallback) else { return }
        remoteLinks = found.map { label, address, fallback in
            RemoteLink(label: label, address: address, fallback: fallback, qr: QRCode.image(for: "\(address)/?k=\(remoteToken)"))
        }
        remoteGuestLinks = found.map { label, address, fallback in
            RemoteLink(label: label, address: address, fallback: fallback, qr: QRCode.image(for: "\(address)/?k=\(remoteGuestToken)"))
        }
    }

    func offerStartupPairing() {
        startupPairingPending = !phoneConnectedThisLaunch
        showStartupPairingIfReady()
    }

    func showStartupPairingIfReady() {
        guard let tv, startupPairingPending, !phoneConnectedThisLaunch,
              tv.setup == nil, tv.profilePicker == nil, tv.mode == .launcher else { return }
        startupPairingPending = false
        guard tv.preferences.showPairingAtLaunch else { return }
        startupPairingVisible = true
        tv.pairing = true
    }

    func noteRemoteConnection() {
        phoneConnectedThisLaunch = true
        startupPairingPending = false
        if startupPairingVisible, let tv {
            tv.pairing = false
        }
    }

    func notePairingDismissed() {
        startupPairingVisible = false
    }

    // MARK: - Remote State

    func remoteState() -> [String: Any] {
        guard let tv else { return [:] }
        phonePaired = true
        if remotePort != 0, phonePort != Int(remotePort) { phonePort = Int(remotePort) }
        noteRemoteConnection()
        tv.notePhoneDuringSetup()

        let sheetName = tv.activeSheet?.remoteName ?? ""

        var state: [String: Any] = [
            "device": tv.deviceName,
            "addresses": origins,
            "home": homeOrigin ?? "",
            "mode": "launcher",
            "audioDevice": tv.currentAudioDevice?.name ?? "",
            "apps": tv.arrangedServices.map { service -> [String: Any] in
                ["id": service.id, "name": service.name, "icon": Icons.image(for: service) != nil,
                 "pinned": tv.isPinned(service.id), "canMoveEarlier": tv.canMoveApp(service.id, by: -1),
                 "canMoveLater": tv.canMoveApp(service.id, by: 1)]
            },
            "profile": tv.profile.name,
            "focus": String(describing: tv.focus),
            "sheet": sheetName,
            "autoSkip": tv.autoSkip,
            "autoNext": tv.autoNext,
            "keepMacAwake": tv.keepMacAwake,
            "lidOverride": tv.lidOverride,
            "lidStatus": tv.lidStatus,
            "accessibilityAllowed": AXIsProcessTrusted(),
            "systemPointerAllowed": SystemPointer.isAllowed,
            "pointerPermissionPane": BrowserSession.permissionPane,
            "sleepMinutes": tv.sleepMinutesLeft,
        ]
        state["displaySetup"] = ["displays": tv.displaySetup, "fullscreen": tv.window?.styleMask.contains(.fullScreen) ?? false]
        state["displaysSleeping"] = tv.effectiveDisplaysSleeping
        state["screenLocked"] = tv.effectiveScreenLocked
        state["lockScreenPolicy"] = tv.screenLockPolicy.label
        let wakeInfo = tv.networkWakeInfo
        var networkWake: [String: Any] = [
            "bonjourName": wakeInfo.bonjourName ?? "",
            "macAddress": wakeInfo.macAddress ?? "",
        ]
        if let enabled = wakeInfo.wakeForNetworkAccess {
            networkWake["enabled"] = enabled
        }
        state["networkWake"] = networkWake
        state["websitePlayer"] = tv.browserPreferences.choice(for: tv.profile.id).rawValue
        state["braveInstalled"] = tv.braveInstalled
        state["websitePlayers"] = tv.websitePlayers.map { ["id": $0.choice.rawValue, "name": $0.name] }
        state["youtubeCasting"] = tv.youtubeCastingEnabled
        state["cast"] = tv.castRemoteState()

        if tv.externalBrowser != nil {
            state["externalBrowser"] = [
                "name": tv.externalBrowser?.name ?? String(localized: "Browser"),
                "service": tv.externalBrowserService?.name ?? String(localized: "Website"),
                "accessibilityAllowed": AXIsProcessTrusted(),
                "permissionPane": BrowserSession.permissionPane,
                "error": tv.externalBrowserError ?? "",
                "opening": tv.externalBrowserOpening
            ]
        }
        if tv.playbackCoordinator.iinaOpen {
            state["mode"] = "player"
            state["externalPlayer"] = ["name": "IINA", "status": tv.iinaPlaybackStatus, "error": tv.iinaPlaybackError ?? ""]
        }
        state["iinaInstalled"] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.colliderli.iina") != nil

        if let movie = tv.currentLocalMovie {
            state["currentLocalMovie"] = ["id": PhoneFiles.id(for: movie.url), "title": movie.displayTitle, "player": tv.localMoviePlayer]
        }
        if case .player(let service) = tv.mode {
            state["mode"] = "player"
            state["current"] = ["id": service.id, "name": service.name]
        } else if tv.mode == .movie, let player = tv.moviePlayer {
            state["mode"] = "player"
            state["current"] = ["id": "movies", "name": player.movie.displayTitle]
            state["movie"] = ["time": player.time, "duration": player.duration, "playing": player.playing,
                              "failure": player.engine.renderFailure ?? ""]
        }
        state["artwork"] = artworkMovie.map { tv.movieLibrary.posters[$0.path] != nil } ?? false
        let playback = tv.playbackCoordinator
        if let cover = tv.launchCover, !cover.ready, !cover.canceling {
            state["opening"] = ["id": cover.service.id, "name": cover.service.name]
        } else if let movie = playback.openingMovie ?? (playback.iinaOpening ? playback.currentLocalMovie : nil) {
            state["opening"] = ["id": "movies", "name": movie.displayTitle]
        }
        if case .player(let service) = tv.mode, let failure = tv.playerFailure {
            state["notice"] = ["kind": PlaybackNotice.Kind.page.rawValue, "title": service.name, "app": service.id,
                               "player": "", "message": failure.message]
        } else if let notice = playback.notice, notice.isCurrent {
            state["notice"] = ["kind": notice.kind.rawValue, "title": notice.title, "app": notice.app ?? "",
                               "player": notice.player, "message": notice.message]
        }
        return state
    }

    /// The movie whose poster the phone shows.
    private var artworkMovie: Movie? {
        guard let playback = tv?.playbackCoordinator else { return nil }
        return playback.moviePlayer?.movie ?? playback.currentLocalMovie ?? playback.noticeMovie
    }

    // MARK: - Remote Routing

    @discardableResult
    func handleGuestCommand(_ command: RemoteCommand) -> Bool {
        switch command {
        case .home, .playPause, .seek, .seekTo, .volume, .mute, .activateBrowser, .browserFullscreen:
            tv?.handle(command, from: .remote)
            return true
        default: return false
        }
    }

    func handleAppsRequest(_ request: HTTPRequest) -> HTTPResponse? {
        guard let tv else { return nil }
        if let response = tv.handleSharesRequest(request) { return response }
        if let response = tv.handleJellyfinRequest(request) { return response }
        // The poster of the movie that's playing, opening or in trouble, for a paired phone's remote.
        if request.method == "GET", request.path == "/artwork" {
            guard let movie = artworkMovie, let tiff = tv.movieLibrary.posters[movie.path]?.tiffRepresentation,
                  let jpeg = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            else { return .json(["error": String(localized: "Not found")], status: "404 Not Found") }
            return HTTPResponse(contentType: "image/jpeg", body: jpeg)
        }
        if request.method == "POST", request.path == "/wake" {
            let woke = tv.wakeDisplays(force: true)
            let locked = tv.effectiveScreenLocked
            let sleeping = tv.effectiveDisplaysSleeping
            let message: String
            if !woke {
                message = String(localized: "The display wake request failed. Try Wake screen again or wake the Mac with its keyboard.")
            } else if locked {
                message = String(localized: "Woke the display. The Mac is locked; unlock it on the Mac, or turn off Require password after display turns off in Lock Screen settings.")
            } else {
                message = String(localized: "Display wake requested.")
            }
            var payload: [String: Any] = [
                "ok": woke,
                "wokeDisplay": woke,
                "displaysSleeping": sleeping,
                "screenLocked": locked,
                "lockScreenPolicy": tv.screenLockPolicy.label,
                "message": message,
            ]
            if !woke { payload["error"] = message }
            return .json(payload, status: woke ? "200 OK" : "503 Service Unavailable")
        }
        if request.method == "POST", request.path == "/system/pointer-settings" {
            if SystemPointer.openPermissionSettings() { return .json(["ok": true]) }
            return .json(["error": String(localized: "Open Privacy & Security on the Mac and allow Mac TV.")],
                         status: "503 Service Unavailable")
        }
        if request.method == "POST", request.path == "/system/lock-screen-settings" {
            if tv.effectiveScreenLocked {
                return .json([
                    "ok": false,
                    "screenLocked": true,
                    "error": String(localized: "Unlock the Mac first, then open Lock Screen settings to turn off password protection on wake."),
                ], status: "409 Conflict")
            }
            let opened = tv.openLockScreenSettings()
            guard opened else {
                return .json(["ok": false, "error": String(localized: "Could not open Lock Screen settings on the Mac.")], status: "500 Internal Server Error")
            }
            return .json([
                "ok": true,
                "lockScreenPolicy": tv.screenLockPolicy.label,
                "message": String(localized: "Opened Lock Screen settings on the Mac. Set Require password after display turns off to Never to wake without a password."),
            ])
        }
        if request.method == "POST", request.path == "/display/select" {
            guard let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
                  let id = body["id"] as? String, tv.selectTVDisplay(id: id) else {
                return .json(["error": String(localized: "Choose a connected display.")], status: "400 Bad Request")
            }
            return .json(["ok": true])
        }
        if request.method == "POST", request.path == "/browser/open" {
            guard let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
                  let address = body["url"] as? String, let url = WebsiteAddress.url(from: address) else {
                return .json(["error": String(localized: "Enter an HTTP or HTTPS website address, such as youtube.com.")], status: "400 Bad Request")
            }
            guard !tv.externalBrowserOpening else {
                return .json(["error": String(localized: "Wait for the website to open, then try again.")], status: "409 Conflict")
            }
            if tv.castYouTube(url: url) {
                return .json(["ok": true])
            }
            let service = Service(id: "browser-session", name: url.host ?? "Website", kind: .web(url))
            // An app-mode window has no address bar, so a new address opens a new window.
            tv.open(service)
            return .json(["ok": true])
        }
        if request.method == "POST", request.path == "/cast/youtube" {
            guard let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
                  let raw = body["url"] as? String,
                  tv.isYouTubeLink(raw) else {
                return .json(["error": String(localized: "Enter a YouTube video link or 11-character video ID.")], status: "400 Bad Request")
            }
            guard !tv.externalBrowserOpening else {
                return .json(["error": String(localized: "Wait for the website to open, then try again.")], status: "409 Conflict")
            }
            let start = (body["startSeconds"] as? NSNumber).flatMap {
                CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.intValue
            }
            guard let videoID = tv.castYouTube(raw: raw, startSeconds: start) else {
                return .json(["error": String(localized: "Enter a YouTube video link or 11-character video ID.")], status: "400 Bad Request")
            }
            return .json(["ok": true, "videoID": videoID])
        }
        if request.method == "POST", request.path == "/browser/preference" {
            guard let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
                  let raw = body["player"] as? String, tv.setWebsitePlayer(raw) else {
                return .json(["error": String(localized: "That website player isn't installed on this Mac.")], status: "400 Bad Request")
            }
            return .json(["ok": true])
        }
        if let response = tv.handleSubtitleRequest(request) ?? tv.handleFilesRequest(request) { return response }
        let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        switch (request.method, request.path) {
        case ("GET", "/macapps"):
            let installed = Set(tv.services.compactMap { service -> String? in
                if case .app(let bundleID) = service.kind { return bundleID }
                return nil
            })
            return .json(InstalledApps.matching(request.query["q"] ?? "").map {
                ["name": $0.name, "bundleID": $0.bundleID, "added": installed.contains($0.bundleID)]
            })
        case ("POST", "/apps/add"):
            let app: AddedApp?
            if let bundleID = body["bundleID"] as? String {
                app = tv.addMacApp(bundleID: bundleID)
            } else if let address = body["url"] as? String {
                app = tv.addWebsite(name: body["name"] as? String, address: address)
            } else {
                app = nil
            }
            guard let app else { return .json(["error": String(localized: "Couldn't add that. Check the address.")], status: "400 Bad Request") }
            return .json(["ok": true, "id": app.id, "name": app.name])
        case ("POST", "/apps/remove"):
            guard let id = body["id"] as? String, tv.arrangedServices.contains(where: { $0.id == id }) else {
                return .json(["error": String(localized: "Choose an app on the home screen.")], status: "400 Bad Request")
            }
            guard tv.removeApp(id) else { return .json(["error": String(localized: "Couldn't remove that app. Check storage and folder permissions on the Mac.")], status: "500 Internal Server Error") }
            return .json(["ok": true])
        case ("POST", "/apps/pin"):
            guard let id = body["id"] as? String, let value = body["pinned"] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID(), tv.arrangedServices.contains(where: { $0.id == id }) else {
                return .json(["error": String(localized: "Choose an app and whether to pin it.")], status: "400 Bad Request")
            }
            guard tv.setPinned(id, value.boolValue) else { return .json(["error": String(localized: "Couldn't save favourites. Check storage and folder permissions on the Mac.")], status: "500 Internal Server Error") }
            return .json(["ok": true])
        case ("POST", "/apps/move"):
            guard let id = body["id"] as? String, let value = body["offset"] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(), value == -1 || value == 1,
                  tv.canMoveApp(id, by: value.intValue) else {
                return .json(["error": String(localized: "That app can't move further in this group.")], status: "400 Bad Request")
            }
            guard tv.moveApp(id, by: value.intValue) else { return .json(["error": String(localized: "Couldn't save that app's position. Check storage on the Mac.")], status: "500 Internal Server Error") }
            return .json(["ok": true])
        default:
            return nil
        }
    }
}
