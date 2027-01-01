import Foundation
import Observation

/// Runs Mac TV's YouTube DIAL receiver (SSDP discovery + DIAL 2.1 HTTP server) so the YouTube app
/// on iPhone, iPad, and Android lists Mac TV directly in "Select a device" alongside smart TVs.
@MainActor
@Observable
final class CastCoordinator {
    static let dialMessageHandlerName = "macTVDial"

    /// Injected into `youtube.com/tv` so Mac TV learns YouTube Leanback's own MDX device UUID
    /// (`yt.leanback.default::mdx-device-id`) and uses it as the DIAL UDN.
    static let youtubeBridgeScript = #"""
    (() => {
      if (window.__macTVDialInstalled) return;
      window.__macTVDialInstalled = true;
      function reportDeviceID() {
        try {
          const raw = localStorage.getItem('yt.leanback.default::mdx-device-id');
          if (!raw) return false;
          const parsed = JSON.parse(raw);
          const id = parsed && typeof parsed.data === 'string' ? parsed.data.trim() : '';
          if (!id) return false;
          window.webkit?.messageHandlers?.macTVDial?.postMessage({ type: 'deviceId', id });
          return true;
        } catch (_) {
          return false;
        }
      }
      if (!reportDeviceID()) {
        let tries = 0;
        const timer = setInterval(() => {
          if (reportDeviceID() || ++tries >= 20) clearInterval(timer);
        }, 500);
      }
    })();
    """#

    @ObservationIgnored weak var tv: TVController?

    private(set) var listeningPort: UInt16?
    private(set) var isCasting = false
    private(set) var deviceUUID: String

    let friendlyName: String
    private let preferences: Preferences
    private let defaults: UserDefaults
    private let enableSSDP: Bool
    private let serverPorts: [UInt16]
    @ObservationIgnored private var server: DIALServer?
    @ObservationIgnored private var discovery: DIALDiscovery?
    @ObservationIgnored private var started = false

    var enabled: Bool {
        get { preferences.youtubeCastingEnabled }
        set {
            guard newValue != preferences.youtubeCastingEnabled else { return }
            preferences.youtubeCastingEnabled = newValue
            syncServices()
        }
    }

    var additionalDataURL: String? { server?.additionalDataURL }

    var isYouTubeRunning: Bool {
        guard let tv else { return false }
        if case .player(let service) = tv.mode, service.id == "youtube" { return true }
        return false
    }

    init(
        tv: TVController? = nil,
        preferences: Preferences = .shared,
        defaults: UserDefaults = .standard,
        deviceName: String = Host.current().localizedName ?? "Mac",
        enableSSDP: Bool = true,
        serverPorts: [UInt16] = Array(56789...56799)
    ) {
        self.tv = tv
        self.preferences = preferences
        self.defaults = defaults
        let cleanName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.friendlyName = cleanName.isEmpty ? "Mac TV" : "\(cleanName) (Mac TV)"
        self.enableSSDP = enableSSDP
        self.serverPorts = serverPorts
        self.deviceUUID = Self.loadOrCreateUUID(defaults: defaults)
    }

    func start() {
        guard !started else { return }
        started = true
        syncServices()
    }

    func stop() {
        started = false
        stopServices()
    }

    /// True when the DIAL server ran out of ports and stopped trying.
    var serverGaveUp: Bool { server?.gaveUp ?? false }

    /// After waking or a network change: rejoin multicast on the current interfaces, and start
    /// casting again if its server gave up on every port while the Mac slept.
    func refreshNetwork() {
        if started, enabled, server?.gaveUp == true {
            Log.cast.notice("Restarting DIAL casting after its server stopped")
            stopServices()
            startServicesIfNeeded()
            return
        }
        discovery?.refreshInterfaces()
    }

    /// Updates the DIAL UDN when `youtube.com/tv` reports its `yt.leanback.default::mdx-device-id`.
    func noteYouTubeDeviceID(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidDeviceUUID(trimmed), trimmed != deviceUUID else { return }
        deviceUUID = trimmed
        defaults.set(trimmed, forKey: Self.uuidKey)
        Log.cast.notice("Synced DIAL device ID with YouTube TV")
    }

    func notePlaybackClosed() {
        isCasting = false
        server?.clearAdditionalData()
    }

    /// Appends our local `additionalDataUrl` when opening YouTube manually from the home screen so
    /// a phone can also discover and join an already-open YouTube session.
    func youtubeLaunchURL(from url: URL) -> URL {
        guard enabled, let additionalDataURL else { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              (host == "youtube.com" || host == "www.youtube.com"),
              components.path == "/tv" || components.path.hasPrefix("/tv/") else { return url }
        var items = components.queryItems ?? []
        guard !items.contains(where: { $0.name.lowercased() == "additionaldataurl" }) else { return url }
        items.append(URLQueryItem(name: "additionalDataUrl", value: additionalDataURL))
        components.queryItems = items
        return components.url ?? url
    }

    /// Starts YouTube playback from a validated YouTube link (e.g. pasted in the phone remote).
    @discardableResult
    func castYouTube(_ link: YouTubeLink) -> Bool {
        guard let tv else { return false }
        tv.screensaverOff()
        if tv.displaysSleeping { tv.wakeDisplays() }
        tv.open(Self.youtubeService(for: link.tvURL))
        isCasting = true
        Log.cast.notice("Started cast YouTube video")
        return true
    }

    /// Launches or updates Mac TV's built-in YouTube TV WebView for a DIAL `POST /apps/YouTube` request.
    @discardableResult
    func launchYouTubeFromDIAL(url: URL) -> Bool {
        guard let tv else { return false }
        tv.screensaverOff()
        if tv.displaysSleeping { tv.wakeDisplays() }
        tv.sheets.closeDismissible()

        if case .player(let service) = tv.mode, service.id == "youtube", let web = tv.webView {
            web.load(URLRequest(url: url))
            tv.bringToFront()
        } else {
            let service = Self.youtubeService(for: url)
            // Always run DIAL sessions in Mac TV's built-in 10-foot YouTube WebView so pairingCode
            // and additionalDataUrl work even when an external browser is chosen for other sites.
            tv.playWebEmbedded(service, url: url)
        }
        isCasting = true
        Log.cast.notice("Launched YouTube from DIAL cast request")
        return true
    }

    private static func youtubeService(for url: URL) -> Service {
        Service(
            id: "youtube",
            name: "YouTube",
            kind: .web(url),
            icon: "youtube.png",
            accent: "#FF2D2D",
            deep: "#2B0606",
            userAgent: UserAgent.smartTV,
            dpadNavigation: false
        )
    }

    func remoteState() -> [String: Any] {
        [
            "enabled": enabled,
            "friendlyName": friendlyName,
            "listening": listeningPort != nil,
            "port": listeningPort.map(Int.init) ?? 0,
            "casting": isCasting,
        ]
    }

    private func syncServices() {
        guard started else { return }
        if enabled {
            startServicesIfNeeded()
        } else {
            stopServices()
        }
    }

    private func startServicesIfNeeded() {
        guard server == nil else { return }
        let dialServer = DIALServer(
            friendlyName: friendlyName,
            deviceUUID: { [weak self] in self?.deviceUUID ?? "" },
            handlers: DIALServer.Handlers(
                isYouTubeRunning: { [weak self] in self?.isYouTubeRunning ?? false },
                onLaunchYouTube: { [weak self] url, _ in
                    self?.launchYouTubeFromDIAL(url: url) ?? false
                },
                onStopYouTube: { [weak self] in
                    self?.isCasting = false
                    self?.tv?.goHome()
                }
            )
        )
        server = dialServer
        dialServer.start(ports: serverPorts) { [weak self] port in
            guard let self else { return }
            self.listeningPort = port
            // The listener can come back ready after a restart; keep one responder, not one per restart.
            if self.enableSSDP, self.discovery == nil {
                let ssd = DIALDiscovery(
                    deviceUUID: { [weak self] in self?.deviceUUID ?? "" },
                    httpPort: { [weak self] in self?.listeningPort }
                )
                self.discovery = ssd
                ssd.start()
            }
        }
    }

    private func stopServices() {
        discovery?.stop()
        discovery = nil
        server?.stop()
        server = nil
        listeningPort = nil
        isCasting = false
    }

    private static let uuidKey = "youtubeDIALDeviceUUID"

    private static func loadOrCreateUUID(defaults: UserDefaults) -> String {
        if let stored = defaults.string(forKey: uuidKey), isValidDeviceUUID(stored) {
            return stored
        }
        let created = UUID().uuidString.lowercased()
        defaults.set(created, forKey: uuidKey)
        return created
    }

    static func isValidDeviceUUID(_ value: String) -> Bool {
        (8...64).contains(value.count) && value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-"
        }
    }
}
