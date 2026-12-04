import Foundation
import Network

/// HTTP request parsed by Mac TV's DIAL REST server (GET, POST, DELETE, OPTIONS).
struct DIALHTTPRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    var keepAlive: Bool { headers["connection"]?.lowercased() != "close" }

    enum ParseResult {
        case incomplete, invalid(String), complete(DIALHTTPRequest, Int)
    }

    static func parseResult(_ data: Data) -> ParseResult {
        let headerLimit = 16 * 1024
        let bodyLimit = 64 * 1024
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > headerLimit ? .invalid("431 Request Header Fields Too Large") : .incomplete
        }
        guard headerEnd.upperBound <= headerLimit,
              let head = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid("431 Request Header Fields Too Large")
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3,
              ["GET", "POST", "DELETE", "OPTIONS"].contains(String(requestLine[0])),
              ["HTTP/1.1", "HTTP/1.0"].contains(String(requestLine[2])),
              requestLine[1].hasPrefix("/") else { return .invalid("400 Bad Request") }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else {
                return .invalid("400 Bad Request")
            }
            let name = line[..<colon].lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { return .invalid("400 Bad Request") }
        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else {
            return .invalid("400 Bad Request")
        }
        guard length <= bodyLimit else { return .invalid("413 Payload Too Large") }
        let bodyStart = headerEnd.upperBound
        guard data.count - bodyStart >= length else { return .incomplete }
        let rawTarget = String(requestLine[1])
        guard !rawTarget.contains("://") else { return .invalid("400 Bad Request") }
        let collapsedTarget = "/" + rawTarget.drop(while: { $0 == "/" })
        guard let components = URLComponents(string: collapsedTarget),
              components.host == nil else { return .invalid("400 Bad Request") }

        // Normalize repeated slashes (e.g. `//apps/YouTube` or `/apps//YouTube`).
        let normalizedPath = "/" + components.path.split(separator: "/").joined(separator: "/")
        var query: [String: String] = [:]
        components.queryItems?.forEach { query[$0.name] = $0.value ?? "" }
        let request = DIALHTTPRequest(
            method: String(requestLine[0]),
            path: normalizedPath,
            query: query,
            headers: headers,
            body: data.subdata(in: bodyStart..<(bodyStart + length))
        )
        return .complete(request, bodyStart + length)
    }
}

/// Sanitized launch payload sent by a YouTube phone app on `POST /apps/YouTube`.
struct DIALYouTubeLaunch: Equatable, Sendable {
    /// Ordered query items to forward to `https://www.youtube.com/tv`.
    let parameters: [(name: String, value: String)]
    let videoID: String?
    let pairingCode: String?

    static func == (lhs: DIALYouTubeLaunch, rhs: DIALYouTubeLaunch) -> Bool {
        lhs.videoID == rhs.videoID
            && lhs.pairingCode == rhs.pairingCode
            && lhs.parameters.count == rhs.parameters.count
            && zip(lhs.parameters, rhs.parameters).allSatisfy { $0.name == $1.name && $0.value == $1.value }
    }

    /// Parses a form-encoded `POST /apps/YouTube` body, dropping control characters and refusing
    /// client-supplied `additionalDataUrl` overrides.
    static func parse(body: Data) -> DIALYouTubeLaunch {
        let raw = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let items = URLComponents(string: "https://dial.local/?" + raw)?.queryItems else {
            return DIALYouTubeLaunch(parameters: [], videoID: nil, pairingCode: nil)
        }
        var forwarded: [(name: String, value: String)] = []
        var videoID: String?
        var pairingCode: String?
        for item in items {
            let key = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = (item.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.count <= 64, value.count <= 512,
                  key.lowercased() != "additionaldataurl",
                  Self.isSafeKey(key),
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { continue }
            if key == "v", YouTubeLink.isValidVideoID(value) { videoID = value }
            if key == "pairingCode", !value.isEmpty { pairingCode = value }
            forwarded.append((name: key, value: value))
        }
        return DIALYouTubeLaunch(parameters: forwarded, videoID: videoID, pairingCode: pairingCode)
    }

    /// Builds the `https://www.youtube.com/tv` URL with `launch=dial`, our local `additionalDataUrl`,
    /// and the phone's pairing/video parameters.
    func launchURL(additionalDataURL: String?) -> URL {
        var components = URLComponents(string: "https://www.youtube.com/tv")!
        var items: [URLQueryItem] = []
        let hasLaunch = parameters.contains { $0.name.lowercased() == "launch" }
        if !hasLaunch {
            items.append(URLQueryItem(name: "launch", value: "dial"))
        }
        for param in parameters {
            items.append(URLQueryItem(name: param.name, value: param.value))
        }
        if let additionalDataURL {
            items.append(URLQueryItem(name: "additionalDataUrl", value: additionalDataURL))
        }
        components.queryItems = items
        return components.url!
    }

    private static func isSafeKey(_ key: String) -> Bool {
        key.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_" || scalar == "-" || scalar == "."
        }
    }
}

/// DIAL 2.1 HTTP/REST server for YouTube casting (`/dd.xml`, `/apps/YouTube`, `/apps/YouTube/dial_data`,
/// `/apps/YouTube/run`).
///
/// Serves private/local network peers only, enforces connection and size limits, and allows CORS
/// only from `https://www.youtube.com` so YouTube's TV web app can post its `screenId`.
@MainActor
final class DIALServer {
    struct Handlers {
        var isYouTubeRunning: @MainActor () -> Bool
        var onLaunchYouTube: @MainActor (URL, DIALYouTubeLaunch) -> Bool
        var onStopYouTube: @MainActor () -> Void
    }

    struct Limits {
        var maxConnections = 24
        var idleSeconds: TimeInterval = 20
        var headerSeconds: TimeInterval = 15
        var bodySeconds: TimeInterval = 15
    }

    @MainActor private final class Client {
        let connection: NWConnection
        var timer: DispatchWorkItem?
        var requestStarted = Date()
        init(_ connection: NWConnection) { self.connection = connection }
    }

    let friendlyName: String
    private let deviceUUID: () -> String
    private let handlers: Handlers
    private let limits: Limits
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var stopped = false
    private(set) var listeningPort: UInt16?
    private(set) var additionalData: [String: String] = [:]
    var activeConnectionCount: Int { clients.count }

    /// Localhost endpoint `youtube.com/tv` posts its `screenId` to (exempt from HTTPS mixed-content blocking).
    var additionalDataURL: String? {
        listeningPort.map { "http://127.0.0.1:\($0)/apps/YouTube/dial_data" }
    }

    init(
        friendlyName: String,
        deviceUUID: @escaping () -> String,
        limits: Limits = Limits(),
        handlers: Handlers
    ) {
        self.friendlyName = friendlyName
        self.deviceUUID = deviceUUID
        self.limits = limits
        self.handlers = handlers
    }

    func clearAdditionalData() {
        additionalData.removeAll()
    }

    func start(ports: [UInt16] = Array(56789...56799), onReady: @escaping @MainActor (UInt16) -> Void) {
        stopped = false
        bind(ports: ports, onReady: onReady)
    }

    /// Every port failed (often after sleep); the cast coordinator starts again on the next wake.
    private(set) var gaveUp = false

    private func bind(ports: [UInt16], onReady: @escaping @MainActor (UInt16) -> Void) {
        guard !stopped else { return }
        guard let port = ports.first, let nwPort = NWEndpoint.Port(rawValue: port) else {
            Log.cast.error("No free port for DIAL HTTP server")
            gaveUp = true
            return
        }
        let next = Array(ports.dropFirst())
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: nwPort)
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated {
                    guard let self else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    switch state {
                    case .ready:
                        guard let self, !self.stopped else { listener?.cancel(); return }
                        self.listeningPort = port
                        Log.cast.notice("DIAL HTTP server listening on port \(port, privacy: .public)")
                        onReady(port)
                    case .failed:
                        listener?.cancel()
                        guard let self, !self.stopped else { return }
                        // Stop advertising a port that no longer answers.
                        self.listeningPort = nil
                        self.bind(ports: next, onReady: onReady)
                    default:
                        break
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            bind(ports: next, onReady: onReady)
        }
    }

    func stop() {
        stopped = true
        listeningPort = nil
        additionalData.removeAll()
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        let active = Array(clients.values)
        clients.removeAll()
        for client in active {
            client.timer?.cancel()
            client.connection.cancel()
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, RemotePeer.isPrivate(connection.endpoint), clients.count < limits.maxConnections else {
            connection.cancel()
            return
        }
        let client = Client(connection)
        clients[ObjectIdentifier(connection)] = client
        connection.start(queue: .main)
        read(client, buffer: Data())
    }

    private func discard(_ client: Client) {
        client.timer?.cancel()
        clients.removeValue(forKey: ObjectIdentifier(client.connection))
        client.connection.cancel()
    }

    private func armCloseDeadline(_ client: Client) {
        client.timer?.cancel()
        let timer = DispatchWorkItem { [weak self, weak client] in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                self.discard(client)
            }
        }
        client.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + limits.idleSeconds, execute: timer)
    }

    private func read(_ client: Client, buffer: Data) {
        guard !stopped, clients[ObjectIdentifier(client.connection)] != nil else { return }
        client.timer?.cancel()
        let hasHeader = buffer.range(of: Data("\r\n\r\n".utf8)) != nil
        let total = hasHeader ? limits.bodySeconds : limits.headerSeconds
        let remaining = max(0, total - Date().timeIntervalSince(client.requestStarted))
        let timer = DispatchWorkItem { [weak self, weak client] in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                self.discard(client)
            }
        }
        client.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + min(limits.idleSeconds, remaining), execute: timer)
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak client] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, let client, self.clients[ObjectIdentifier(client.connection)] != nil else { return }
                client.timer?.cancel()
                var buffer = buffer
                if let data { buffer.append(data) }
                switch DIALHTTPRequest.parseResult(buffer) {
                case .invalid(let status):
                    let response = HTTPResponse(status: status, contentType: "text/plain; charset=utf-8",
                                                body: Data("Invalid DIAL request\n".utf8))
                    self.armCloseDeadline(client)
                    client.connection.send(content: response.serialized(keepAlive: false), completion: .contentProcessed { [weak self, weak client] _ in
                        MainActor.assumeIsolated { if let self, let client { self.discard(client) } }
                    })
                case .incomplete:
                    if isComplete || error != nil { self.discard(client) }
                    else { self.read(client, buffer: buffer) }
                case .complete(let request, let consumed):
                    buffer = Data(buffer.dropFirst(consumed))
                    client.requestStarted = Date()
                    let response = self.respond(to: request, from: client.connection.endpoint)
                    let keepAlive = request.keepAlive && buffer.isEmpty
                    self.armCloseDeadline(client)
                    let leftover = buffer
                    client.connection.send(content: response.serialized(keepAlive: keepAlive), completion: .contentProcessed { [weak self, weak client] sendError in
                        MainActor.assumeIsolated {
                            guard let self, let client else { return }
                            if !keepAlive || sendError != nil { self.discard(client) }
                            else { self.read(client, buffer: leftover) }
                        }
                    })
                }
            }
        }
    }

    /// Handles one parsed DIAL HTTP request. Exposed internally so unit tests can exercise every
    /// route directly.
    /// `peer` is nil only in unit tests, which then stand in for a request from this Mac.
    func respond(to request: DIALHTTPRequest, from peer: NWEndpoint? = nil) -> HTTPResponse {
        let forbidden = HTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: Data())
        // DNS rebinding: a web page that points its own domain at this Mac would otherwise be
        // same-origin. Casting phones address the Mac by the IP in the SSDP reply.
        if let host = request.headers["host"], !Self.isAddressHost(host) { return forbidden }
        // A web page in any browser can send requests here (CORS only hides the answer). Native DIAL
        // clients send no Origin; the only page allowed is YouTube's own.
        let allowedOrigin = youtubeOrigin(request.headers["origin"])
        if request.headers["origin"] != nil, allowedOrigin == nil { return forbidden }
        // dial_data carries the screen ID phones pair with, so only YouTube TV in Mac TV's own
        // player, on this Mac, may set it.
        if request.method == "POST", request.path == "/apps/YouTube/dial_data",
           allowedOrigin == nil || !(peer.map(RemotePeer.isLoopback) ?? true) {
            return forbidden
        }
        if request.method == "OPTIONS" {
            guard let origin = allowedOrigin else {
                return HTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: Data())
            }
            return HTTPResponse(status: "204 No Content", contentType: "text/plain", body: Data(), headers: [
                ("Access-Control-Allow-Origin", origin),
                ("Vary", "Origin"),
                ("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS"),
                ("Access-Control-Allow-Headers", "Content-Type"),
                ("Access-Control-Allow-Private-Network", "true"),
                ("Access-Control-Max-Age", "600"),
            ])
        }

        var response = route(request)
        if let origin = allowedOrigin {
            response.headers += [
                ("Access-Control-Allow-Origin", origin),
                ("Access-Control-Allow-Private-Network", "true"),
                ("Vary", "Origin"),
            ]
        }
        return response
    }

    private func route(_ request: DIALHTTPRequest) -> HTTPResponse {
        let base = baseURL(for: request)
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/dd.xml"):
            let xml = deviceDescriptionXML(baseURL: base)
            return HTTPResponse(
                status: "200 OK",
                contentType: "text/xml; charset=\"utf-8\"",
                body: Data(xml.utf8),
                headers: [("Application-URL", "\(base)/apps/")]
            )

        case ("GET", "/apps/YouTube"):
            let running = handlers.isYouTubeRunning()
            let xml = youtubeStatusXML(running: running)
            return HTTPResponse(
                status: "200 OK",
                contentType: "application/xml; charset=\"utf-8\"",
                body: Data(xml.utf8)
            )

        case ("POST", "/apps/YouTube"):
            let launch = DIALYouTubeLaunch.parse(body: request.body)
            let url = launch.launchURL(additionalDataURL: additionalDataURL)
            guard handlers.onLaunchYouTube(url, launch) else {
                return HTTPResponse(status: "503 Service Unavailable", contentType: "text/plain", body: Data())
            }
            return HTTPResponse(
                status: "201 Created",
                contentType: "text/plain",
                body: Data(),
                headers: [("Location", "\(base)/apps/YouTube/run")]
            )

        case ("POST", "/apps/YouTube/dial_data"):
            updateAdditionalData(from: request.body)
            return HTTPResponse(status: "200 OK", contentType: "text/plain", body: Data())

        case ("DELETE", "/apps/YouTube/run"):
            guard handlers.isYouTubeRunning() else {
                return HTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data())
            }
            additionalData.removeAll()
            handlers.onStopYouTube()
            return HTTPResponse(status: "200 OK", contentType: "text/plain", body: Data())

        default:
            return HTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data())
        }
    }

    private func updateAdditionalData(from body: Data) {
        let raw = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let items = URLComponents(string: "https://dial.local/?" + raw)?.queryItems else { return }
        var parsed: [String: String] = [:]
        for item in items {
            let key = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = (item.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isValidXMLElementName(key), value.count <= 1024,
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { continue }
            parsed[key] = value
            if parsed.count >= 16 { break }
        }
        additionalData = parsed
    }

    private func baseURL(for request: DIALHTTPRequest) -> String {
        if let host = request.headers["host"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !host.isEmpty,
           !host.contains(where: { $0.isWhitespace || $0 == "/" }) {
            return "http://\(host)"
        }
        let ip = LAN.ipv4() ?? "127.0.0.1"
        let port = listeningPort ?? 56789
        return "http://\(ip):\(port)"
    }

    /// An IP literal (v4 or bracketed v6) or localhost, with an optional port: never a DNS name.
    static func isAddressHost(_ raw: String) -> Bool {
        var host = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasPrefix("[") {
            guard let end = host.firstIndex(of: "]") else { return false }
            return IPv6Address(String(host[host.index(after: host.startIndex)..<end])) != nil
        }
        if let colon = host.lastIndex(of: ":") { host = String(host[..<colon]) }
        return host == "localhost" || IPv4Address(host) != nil
    }

    private func youtubeOrigin(_ origin: String?) -> String? {
        guard let origin, let url = URL(string: origin),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "youtube.com" || host == "www.youtube.com" || host == "m.youtube.com" else {
            return nil
        }
        return origin
    }

    private func deviceDescriptionXML(baseURL: String) -> String {
        let safeBase = Self.xmlEscape(baseURL)
        let safeName = Self.xmlEscape(friendlyName)
        let safeUUID = Self.xmlEscape(deviceUUID())
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0">
          <specVersion>
            <major>1</major>
            <minor>0</minor>
          </specVersion>
          <URLBase>\(safeBase)</URLBase>
          <device>
            <deviceType>\(DIALDiscovery.deviceType)</deviceType>
            <friendlyName>\(safeName)</friendlyName>
            <manufacturer>Mac TV</manufacturer>
            <modelName>Mac TV</modelName>
            <UDN>uuid:\(safeUUID)</UDN>
          </device>
        </root>
        """
    }

    private func youtubeStatusXML(running: Bool) -> String {
        let state = running ? "running" : "stopped"
        let linkLine = running ? "\n  <link rel=\"run\" href=\"run\"/>" : ""
        let dataBlock: String
        if running, !additionalData.isEmpty {
            let entries = additionalData.keys.sorted().map { key in
                "    <\(key)>\(Self.xmlEscape(additionalData[key] ?? ""))</\(key)>"
            }.joined(separator: "\n")
            dataBlock = "\n  <additionalData>\n\(entries)\n  </additionalData>"
        } else {
            dataBlock = ""
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <service xmlns="urn:dial-multiscreen-org:schemas:dial" dialVer="2.1">
          <name>YouTube</name>
          <options allowStop="true"/>
          <state>\(state)</state>\(linkLine)\(dataBlock)
        </service>
        """
    }

    static func xmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    static func isValidXMLElementName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64, let first = name.unicodeScalars.first else { return false }
        let startsOK = (first >= "a" && first <= "z") || (first >= "A" && first <= "Z") || first == "_"
        guard startsOK else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_" || scalar == "-"
        }
    }
}
