import Foundation
import Network
import Testing
@testable import MacTV

@Suite @MainActor
struct YouTubeDIALTests {
    private func makeTempFolder() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("work/tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func makePreferences() -> (Preferences, UserDefaults, String) {
        let suite = "local.couch.tv.dial-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (Preferences(defaults: defaults), defaults, suite)
    }

    @Test
    func ssdpRequestParsingAndSubnetMatching() throws {
        let valid = """
        M-SEARCH * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        MAN: "ssdp:discover"\r
        MX: 2\r
        ST: urn:dial-multiscreen-org:service:dial:1\r
        \r
        """
        let parsed = try #require(SSDPRequest.parse(Data(valid.utf8)))
        #expect(parsed.matchesDIAL)

        let ssdpAll = "M-SEARCH * HTTP/1.1\r\nST: ssdp:all\r\n\r\n"
        #expect(SSDPRequest.parse(Data(ssdpAll.utf8))?.matchesDIAL == true)

        let unrelated = "M-SEARCH * HTTP/1.1\r\nST: urn:schemas-upnp-org:service:AVTransport:1\r\n\r\n"
        #expect(SSDPRequest.parse(Data(unrelated.utf8))?.matchesDIAL == false)

        let notify = "NOTIFY * HTTP/1.1\r\nST: urn:dial-multiscreen-org:service:dial:1\r\n\r\n"
        #expect(SSDPRequest.parse(Data(notify.utf8))?.matchesDIAL == false)

        let reply = String(decoding: DIALDiscovery.response(
            location: "http://192.168.1.20:56789/dd.xml",
            uuid: "12345678-1234-1234-1234-1234567890ab"
        ), as: UTF8.self)
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(reply.contains("LOCATION: http://192.168.1.20:56789/dd.xml\r\n"))
        #expect(reply.contains("ST: urn:dial-multiscreen-org:service:dial:1\r\n"))
        #expect(reply.contains("USN: uuid:12345678-1234-1234-1234-1234567890ab::urn:dial-multiscreen-org:service:dial:1\r\n"))

        let wifi = LANInterface(name: "en0", address: "192.168.1.20", addressValue: 0xC0A80114, netmaskValue: 0xFFFFFF00)
        let eth = LANInterface(name: "en1", address: "10.0.5.10", addressValue: 0x0A00050A, netmaskValue: 0xFFFFFF00)
        #expect(DIALDiscovery.responseAddress(forPeerIPv4: 0x0A000533, interfaces: [wifi, eth]) == "10.0.5.10")
        #expect(DIALDiscovery.responseAddress(forPeerIPv4: 0xC0A80199, interfaces: [wifi, eth]) == "192.168.1.20")
        #expect(DIALDiscovery.isPrivateIPv4(0xC0A80199))
        #expect(!DIALDiscovery.isPrivateIPv4(0x08080808))
    }

    @Test
    func dialLaunchSanitizesPayloadAndBlocksAdditionalDataOverride() throws {
        let body = Data("pairingCode=abc-123&v=dQw4w9WgXcQ&t=42&theme=cl&additionalDataUrl=http://evil.example/steal".utf8)
        let launch = DIALYouTubeLaunch.parse(body: body)
        #expect(launch.pairingCode == "abc-123")
        #expect(launch.videoID == "dQw4w9WgXcQ")
        #expect(!launch.parameters.contains { $0.name.lowercased() == "additionaldataurl" })

        let url = launch.launchURL(additionalDataURL: "http://127.0.0.1:56789/apps/YouTube/dial_data")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.host == "www.youtube.com")
        #expect(components.path == "/tv")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["launch"] == "dial")
        #expect(items["pairingCode"] == "abc-123")
        #expect(items["v"] == "dQw4w9WgXcQ")
        #expect(items["t"] == "42")
        #expect(items["additionalDataUrl"] == "http://127.0.0.1:56789/apps/YouTube/dial_data")
    }

    @Test
    func dialServerHandlesDiscoveryLaunchAdditionalDataCORSAndStop() {
        var running = false
        var launchedURL: URL?
        var launchedPayload: DIALYouTubeLaunch?
        var stopped = false

        let server = DIALServer(
            friendlyName: "Living Room Mac (Mac TV)",
            deviceUUID: { "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" },
            handlers: .init(
                isYouTubeRunning: { running },
                onLaunchYouTube: { url, payload in
                    running = true
                    launchedURL = url
                    launchedPayload = payload
                    return true
                },
                onStopYouTube: {
                    running = false
                    stopped = true
                }
            )
        )

        // Device description XML includes Application-URL and friendly name.
        let dd = server.respond(to: DIALHTTPRequest(method: "GET", path: "/dd.xml", query: [:],
                                                    headers: ["host": "192.168.1.20:56789"], body: Data()))
        #expect(dd.status == "200 OK")
        #expect(dd.headers.contains { $0.0 == "Application-URL" && $0.1 == "http://192.168.1.20:56789/apps/" })
        let ddXML = String(decoding: dd.body, as: UTF8.self)
        #expect(ddXML.contains("<friendlyName>Living Room Mac (Mac TV)</friendlyName>"))
        #expect(ddXML.contains("<UDN>uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee</UDN>"))

        // Stopped status before launch.
        let before = server.respond(to: DIALHTTPRequest(method: "GET", path: "/apps/YouTube", query: [:], headers: [:], body: Data()))
        #expect(before.status == "200 OK")
        #expect(String(decoding: before.body, as: UTF8.self).contains("<state>stopped</state>"))

        // Unknown apps return 404.
        #expect(server.respond(to: DIALHTTPRequest(method: "GET", path: "/apps/OtherApp", query: [:], headers: [:], body: Data())).status == "404 Not Found")

        // Launch YouTube via POST /apps/YouTube.
        let postBody = Data("pairingCode=pair-999&v=dQw4w9WgXcQ&theme=cl".utf8)
        let launch = server.respond(to: DIALHTTPRequest(method: "POST", path: "/apps/YouTube", query: [:],
                                                        headers: ["host": "192.168.1.20:56789"], body: postBody))
        #expect(launch.status == "201 Created")
        #expect(launch.headers.contains { $0.0 == "Location" && $0.1 == "http://192.168.1.20:56789/apps/YouTube/run" })
        #expect(launchedPayload?.pairingCode == "pair-999")
        #expect(launchedURL?.absoluteString.contains("pairingCode=pair-999") == true)

        // CORS preflight allows youtube.com and rejects other origins.
        let okCors = server.respond(to: DIALHTTPRequest(method: "OPTIONS", path: "/apps/YouTube/dial_data", query: [:],
                                                        headers: ["origin": "https://www.youtube.com"], body: Data()))
        #expect(okCors.status == "204 No Content")
        #expect(okCors.headers.contains { $0.0 == "Access-Control-Allow-Origin" && $0.1 == "https://www.youtube.com" })

        let badCors = server.respond(to: DIALHTTPRequest(method: "OPTIONS", path: "/apps/YouTube/dial_data", query: [:],
                                                         headers: ["origin": "https://evil.example"], body: Data()))
        #expect(badCors.status == "403 Forbidden")

        // Posting dial_data populates <additionalData> on GET /apps/YouTube.
        let dataPost = server.respond(to: DIALHTTPRequest(method: "POST", path: "/apps/YouTube/dial_data", query: [:],
                                                          headers: ["origin": "https://www.youtube.com"],
                                                          body: Data("screenId=screen-123&theme=cl".utf8)))
        #expect(dataPost.status == "200 OK")

        // Only YouTube's page on this Mac may set the screen ID: not a LAN device, and not without
        // YouTube's Origin (a no-cors POST from any other web page).
        let lanPeer = NWEndpoint.hostPort(host: "192.168.1.50", port: 5000)
        let loopback = NWEndpoint.hostPort(host: "127.0.0.1", port: 5000)
        #expect(server.respond(to: DIALHTTPRequest(method: "POST", path: "/apps/YouTube/dial_data", query: [:],
                                                   headers: ["origin": "https://www.youtube.com"],
                                                   body: Data("screenId=attacker".utf8)), from: lanPeer).status == "403 Forbidden")
        #expect(server.respond(to: DIALHTTPRequest(method: "POST", path: "/apps/YouTube/dial_data", query: [:],
                                                   headers: [:], body: Data("screenId=attacker".utf8)), from: loopback).status == "403 Forbidden")
        #expect(server.respond(to: DIALHTTPRequest(method: "POST", path: "/apps/YouTube/dial_data", query: [:],
                                                   headers: ["origin": "https://www.youtube.com"],
                                                   body: Data("screenId=screen-123&theme=cl".utf8)), from: loopback).status == "200 OK")

        // Another web page can't launch or stop YouTube, and a rebinding DNS name is turned away.
        launchedPayload = nil
        #expect(server.respond(to: DIALHTTPRequest(method: "POST", path: "/apps/YouTube", query: [:],
                                                   headers: ["origin": "https://evil.example"], body: postBody),
                               from: lanPeer).status == "403 Forbidden")
        #expect(launchedPayload == nil)
        #expect(server.respond(to: DIALHTTPRequest(method: "GET", path: "/apps/YouTube", query: [:],
                                                   headers: ["host": "rebind.evil.example:56789"], body: Data()),
                               from: lanPeer).status == "403 Forbidden")
        #expect(DIALServer.isAddressHost("192.168.1.20:56789"))
        #expect(DIALServer.isAddressHost("[fe80::1]:56789"))
        #expect(DIALServer.isAddressHost("localhost"))
        #expect(!DIALServer.isAddressHost("mac.local:56789"))
        #expect(!DIALServer.isAddressHost("evil.example"))

        let runningStatus = server.respond(to: DIALHTTPRequest(method: "GET", path: "/apps/YouTube", query: [:], headers: [:], body: Data()))
        let runningXML = String(decoding: runningStatus.body, as: UTF8.self)
        #expect(runningXML.contains("<state>running</state>"))
        #expect(runningXML.contains("<link rel=\"run\" href=\"run\"/>"))
        #expect(runningXML.contains("<screenId>screen-123</screenId>"))

        // DELETE stops YouTube and clears additionalData.
        #expect(server.respond(to: DIALHTTPRequest(method: "DELETE", path: "/apps/YouTube/run", query: [:], headers: [:], body: Data())).status == "200 OK")
        #expect(stopped)
        #expect(server.additionalData.isEmpty)
        #expect(server.respond(to: DIALHTTPRequest(method: "DELETE", path: "/apps/YouTube/run", query: [:], headers: [:], body: Data())).status == "404 Not Found")
    }

    @Test
    func dialServerHandlesLoopbackTCPAndDoubleSlashPath() async throws {
        var launched: DIALYouTubeLaunch?
        let server = DIALServer(
            friendlyName: "Loopback Mac (Mac TV)",
            deviceUUID: { "11111111-2222-3333-4444-555555555555" },
            handlers: .init(
                isYouTubeRunning: { launched != nil },
                onLaunchYouTube: { _, payload in launched = payload; return true },
                onStopYouTube: { launched = nil }
            )
        )
        defer { server.stop() }

        var chosenPort: UInt16?
        let base = UInt16.random(in: 35000...48000)
        server.start(ports: Array(base..<(base + 20))) { chosenPort = $0 }
        for _ in 0..<100 where chosenPort == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let port = try #require(chosenPort)

        let ddReq = Data("GET /dd.xml HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n".utf8)
        let ddRes = try await sendTCPRequest(ddReq, port: port)
        #expect(ddRes.hasPrefix("HTTP/1.1 200 OK"))
        #expect(ddRes.contains("Application-URL: http://127.0.0.1:\(port)/apps/"))

        let body = Data("pairingCode=tcp-pair-1&v=dQw4w9WgXcQ".utf8)
        let postReq = Data("POST //apps/YouTube HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        let postRes = try await sendTCPRequest(postReq, port: port)
        #expect(postRes.hasPrefix("HTTP/1.1 201 Created"))
        #expect(launched?.pairingCode == "tcp-pair-1")
        #expect(launched?.videoID == "dQw4w9WgXcQ")

        server.stop()
        #expect(server.listeningPort == nil)
        #expect(server.activeConnectionCount == 0)
    }

    @Test
    func coordinatorIntegratesDIALLauchingUUIDSyncSettingsAndRemote() async throws {
        let folder = try makeTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (preferences, defaults, suite) = makePreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let base = UInt16.random(in: 48100...55000)
        let coordinator = CastCoordinator(
            preferences: preferences,
            defaults: defaults,
            deviceName: "Studio Mac",
            enableSSDP: false,
            serverPorts: Array(base..<(base + 20))
        )
        defer { coordinator.stop() }
        var services = AppServices()
        services.preferences = preferences
        let tv = TVController(library: AppLibrary(folder: folder), browserPreferences: BrowserPreferences(defaults: defaults),
                              services: services, castCoordinator: coordinator)

        // Off until the viewer turns it on.
        #expect(!tv.youtubeCastingEnabled)
        preferences.youtubeCastingEnabled = true
        #expect(tv.youtubeCastingEnabled)
        tv.startCasting()
        for _ in 0..<100 where coordinator.listeningPort == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let port = try #require(coordinator.listeningPort)
        #expect(coordinator.additionalDataURL == "http://127.0.0.1:\(port)/apps/YouTube/dial_data")

        // Manual YouTube launch gets additionalDataUrl appended.
        let decorated = coordinator.youtubeLaunchURL(from: URL(string: "https://www.youtube.com/tv")!)
        #expect(decorated.absoluteString.contains("additionalDataUrl="))

        // Syncing MDX device ID updates DIAL UUID and rejects garbage.
        coordinator.noteYouTubeDeviceID("abcdef01-2345-6789-abcd-ef0123456789")
        #expect(coordinator.deviceUUID == "abcdef01-2345-6789-abcd-ef0123456789")
        coordinator.noteYouTubeDeviceID("bad id!")
        #expect(coordinator.deviceUUID == "abcdef01-2345-6789-abcd-ef0123456789")

        // DIAL launch wakes screensaver and opens YouTube embedded even if Brave is chosen.
        tv.browserPreferences.setChoice(.brave, for: tv.profile.id)
        tv.showScreensaver()
        let dialURL = URL(string: "https://www.youtube.com/tv?launch=dial&pairingCode=code-1&additionalDataUrl=http%3A%2F%2F127.0.0.1%3A\(port)%2Fapps%2FYouTube%2Fdial_data")!
        #expect(coordinator.launchYouTubeFromDIAL(url: dialURL))
        #expect(!tv.screensaver)
        #expect(tv.webView != nil)
        #expect(coordinator.isCasting)
        #expect(coordinator.isYouTubeRunning)
        #expect(!tv.idleForUpdate)

        // Going home clears casting immediately even while the launch cover is active.
        tv.goHome()
        #expect(!coordinator.isCasting)

        // Remote endpoints cast YouTube links, toggle setting, and block guests.
        tv.browserPreferences.setChoice(.embedded, for: tv.profile.id)
        let pairing = PairingStore(folder: folder)
        let owner = try pairing.issue(name: "Owner", guest: false)
        let guest = try pairing.issue(name: "Guest", guest: true)
        let remote = RemoteServer(
            token: "",
            onCommand: { tv.handle($0, from: .remote) },
            state: { tv.remoteState() },
            icon: { _ in nil },
            routes: { tv.handleAppsRequest($0) },
            pairing: pairing,
            defaults: defaults,
            onGuestCommand: { tv.handleGuestCommand($0) }
        )

        func post(_ path: String, token: String, json: [String: Any]) throws -> HTTPResponse {
            let body = try JSONSerialization.data(withJSONObject: json)
            return remote.respond(to: HTTPRequest(method: "POST", path: path, query: [:], headers: ["x-couch-key": token], body: body))
        }

        #expect(try post("/cast/youtube", token: guest, json: ["url": "https://youtu.be/dQw4w9WgXcQ"]).status == "403 Forbidden")
        #expect(try post("/cast/youtube", token: owner, json: ["url": "https://example.com/nope"]).status == "400 Bad Request")
        #expect(try post("/cast/youtube", token: owner, json: ["url": "https://youtu.be/dQw4w9WgXcQ", "startSeconds": 33]).status == "200 OK")
        if case .player(let service) = tv.mode, case .web(let url) = service.kind {
            #expect(service.id == "youtube")
            #expect(url.absoluteString == "https://www.youtube.com/tv#/watch?v=dQw4w9WgXcQ&t=33s")
        } else {
            Issue.record("Expected YouTube player after /cast/youtube")
        }

        // Setting toggle via Settings panel and phone remote turns DIAL off and stops listening.
        tv.activateSetting(.youtubeCasting)
        #expect(!tv.youtubeCastingEnabled)
        #expect(coordinator.listeningPort == nil)

        #expect(try post("/cmd", token: owner, json: ["a": "setting", "k": "youtubeCasting", "v": true]).status == "200 OK")
        #expect(tv.youtubeCastingEnabled)
    }

    private func sendTCPRequest(_ request: Data, port: UInt16) async throws -> String {
        @MainActor final class RequestState {
            var finished = false
            let connection: NWConnection
            let continuation: CheckedContinuation<String, Error>

            init(connection: NWConnection, continuation: CheckedContinuation<String, Error>) {
                self.connection = connection
                self.continuation = continuation
            }

            func complete(_ result: Result<String, Error>) {
                guard !finished else { return }
                finished = true
                connection.cancel()
                continuation.resume(with: result)
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let state = RequestState(connection: connection, continuation: continuation)
            connection.stateUpdateHandler = { connState in
                MainActor.assumeIsolated {
                    switch connState {
                    case .ready:
                        connection.send(content: request, completion: .contentProcessed { error in
                            MainActor.assumeIsolated {
                                if let error { state.complete(.failure(error)); return }
                                connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, _, recvError in
                                    MainActor.assumeIsolated {
                                        if let recvError { state.complete(.failure(recvError)); return }
                                        state.complete(.success(String(decoding: data ?? Data(), as: UTF8.self)))
                                    }
                                }
                            }
                        })
                    case .failed(let error):
                        state.complete(.failure(error))
                    default:
                        break
                    }
                }
            }
            connection.start(queue: .main)
        }
    }
}
