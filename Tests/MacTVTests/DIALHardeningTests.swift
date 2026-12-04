import Foundation
import Network
import Testing
@testable import MacTV

@Suite @MainActor struct DIALHardeningTests {
    @Test func ssdpRepliesAreCappedPerPhoneAndOverall() {
        var limiter = SSDPReplyLimiter(perPeerPerSecond: 4, totalPerSecond: 30)
        let phone: UInt32 = 0xC0A8_0132
        // A phone's few search packets all get answers; a fifth within the second doesn't.
        var answeredPhone = 0
        for step in 0..<4 where limiter.allow(peer: phone, now: 10 + Double(step) * 0.1) { answeredPhone += 1 }
        #expect(answeredPhone == 4)
        let fifth = limiter.allow(peer: phone, now: 10.5)
        #expect(!fifth)
        // A second later it's answered again.
        let later = limiter.allow(peer: phone, now: 11.2)
        #expect(later)

        // A flood from many (possibly spoofed) addresses stops at the overall cap.
        var flood = SSDPReplyLimiter(perPeerPerSecond: 4, totalPerSecond: 30)
        var answered = 0
        for step in 0..<500 where flood.allow(peer: 0x0A00_0000 + UInt32(step), now: 20 + Double(step) * 0.001) { answered += 1 }
        #expect(answered == 30)
    }

    @Test func castingStartsAgainAfterItsServerGaveUp() async throws {
        let suite = "dial-hardening-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: defaults)
        preferences.youtubeCastingEnabled = true

        // Something else holds the only casting port, so the server gives up.
        let port = UInt16.random(in: 48100...55000)
        let holder = RemoteServer(token: "", onCommand: { _ in }, state: { [:] }, icon: { _ in nil }, routes: { _ in nil },
                                  defaults: defaults)
        var held: UInt16?
        holder.start(ports: [port]) { held = $0 }
        for _ in 0..<100 where held == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(held == port)

        let coordinator = CastCoordinator(preferences: preferences, defaults: defaults, deviceName: "Test Mac",
                                          enableSSDP: false, serverPorts: [port])
        defer { coordinator.stop() }
        coordinator.start()
        for _ in 0..<150 where !coordinator.serverGaveUp { try await Task.sleep(for: .milliseconds(20)) }
        #expect(coordinator.serverGaveUp)
        #expect(coordinator.listeningPort == nil)

        // After waking, with the port free again, casting comes back.
        holder.stop()
        try await Task.sleep(for: .milliseconds(200))
        coordinator.refreshNetwork()
        for _ in 0..<150 where coordinator.listeningPort == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(coordinator.listeningPort == port)
        #expect(!coordinator.serverGaveUp)
    }
}
