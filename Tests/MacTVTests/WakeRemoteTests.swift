import AppKit
import Foundation
import Testing
@testable import MacTV

@Suite @MainActor struct WakeRemoteTests {
    private func withTempFolder(_ body: @MainActor (URL) throws -> Void) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("work/tests/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test func wakeAndLockSettingsEndpointsServeTrustedRemotesAndBlockGuests() throws {
        _ = NSApplication.shared
        try withTempFolder { folder in
            AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) }
            let tv = TVController(library: AppLibrary(folder: folder))
            var wakeCalls = 0
            var openSettingsCalls = 0
            var locked = true
            tv.displayCoordinator.displayWake = { wakeCalls += 1; return true }
            tv.displayCoordinator.checkDisplaysAsleep = { false }
            tv.displayCoordinator.checkScreenLocked = { locked }
            tv.displayCoordinator.readScreenLockPolicy = { .immediate }
            tv.displayCoordinator.readNetworkWakeInfo = {
                .init(wakeForNetworkAccess: true, macAddress: "00:11:22:33:44:55", bonjourName: "living-room.local")
            }
            tv.openLockScreenSettingsHandler = { openSettingsCalls += 1; return true }

            let suite = "wake-remote-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = PairingStore(folder: folder)
            let owner = try store.issue(name: "Owner", guest: false)
            let guest = try store.issue(name: "Guest", guest: true)
            let server = RemoteServer(
                token: "",
                onCommand: { tv.handle($0, from: .remote) },
                state: { tv.remoteState() },
                icon: { _ in nil },
                routes: { tv.handleAppsRequest($0) },
                pairing: store,
                defaults: defaults
            )

            @MainActor func post(_ path: String, token: String) throws -> (String, [String: Any]) {
                let response = server.respond(to: HTTPRequest(method: "POST", path: path, query: [:],
                                                              headers: ["x-couch-key": token], body: Data("{}".utf8)))
                let json = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
                return (response.status, json)
            }

            // Guests cannot wake, open Lock Screen settings, or read networkWake / lockScreenPolicy.
            #expect(try post("/wake", token: guest).0 == "403 Forbidden")
            #expect(try post("/system/lock-screen-settings", token: guest).0 == "403 Forbidden")
            let guestStateResp = server.respond(to: HTTPRequest(method: "GET", path: "/state", query: [:],
                                                                headers: ["x-couch-key": guest], body: Data()))
            let guestState = try #require(try JSONSerialization.jsonObject(with: guestStateResp.body) as? [String: Any])
            #expect(guestState["networkWake"] == nil)
            #expect(guestState["lockScreenPolicy"] == nil)

            // Trusted remote reads lock, policy, and wake metadata in /state.
            let ownerStateResp = server.respond(to: HTTPRequest(method: "GET", path: "/state", query: [:],
                                                                headers: ["x-couch-key": owner], body: Data()))
            let ownerState = try #require(try JSONSerialization.jsonObject(with: ownerStateResp.body) as? [String: Any])
            #expect(ownerState["screenLocked"] as? Bool == true)
            #expect(ownerState["lockScreenPolicy"] as? String == "Immediate")
            let networkWake = try #require(ownerState["networkWake"] as? [String: Any])
            #expect(networkWake["macAddress"] as? String == "00:11:22:33:44:55")
            #expect(networkWake["enabled"] as? Bool == true)

            // POST /wake succeeds and reports that the Mac is locked.
            let (wakeStatus, wakeBody) = try post("/wake", token: owner)
            #expect(wakeStatus == "200 OK")
            #expect(wakeBody["wokeDisplay"] as? Bool == true)
            #expect(wakeBody["screenLocked"] as? Bool == true)
            #expect((wakeBody["message"] as? String)?.contains("Lock Screen") == true)
            #expect(wakeCalls == 1)

            // Opening Lock Screen settings while locked reports 409 Conflict without opening Settings.
            let (lockedStatus, _) = try post("/system/lock-screen-settings", token: owner)
            #expect(lockedStatus == "409 Conflict")
            #expect(openSettingsCalls == 0)

            // Once unlocked, opening Lock Screen settings succeeds.
            locked = false
            let (openStatus, openBody) = try post("/system/lock-screen-settings", token: owner)
            #expect(openStatus == "200 OK")
            #expect(openBody["ok"] as? Bool == true)
            #expect(openSettingsCalls == 1)
        }
    }

    @Test func powerSettingsIncludesLockScreenRowAndOpensSettings() throws {
        _ = NSApplication.shared
        try withTempFolder { folder in
            AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) }
            let tv = TVController(library: AppLibrary(folder: folder))
            tv.displayCoordinator.readScreenLockPolicy = { .off }
            var opened = 0
            tv.openLockScreenSettingsHandler = { opened += 1; return true }

            #expect(SettingsPanel.Section.power.rows.contains(.lockScreen))
            #expect(SettingsPanel.Row.lockScreen.okVerb == "Open")
            tv.settings = SettingsPanel(section: .power, open: true, row: 0)
            tv.activateSetting(.lockScreen)
            #expect(opened == 1)
            #expect(tv.screenLockPolicy == .off)
        }
    }
}
