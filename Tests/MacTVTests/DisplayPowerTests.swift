import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import Testing
@testable import MacTV

/// Holds what a test's closures record. They run on the test's own thread, one at a time.
private final class Record<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

@Suite struct DisplayPowerTests {
    @Test func successfulWakeReleasesTheAcquiredAssertion() {
        let released = Record<IOPMAssertionID?>(nil)
        var scheduled: (@Sendable () -> Void)?
        let result = DisplayPower.wake(declare: { id in id = 73; return kIOReturnSuccess },
                                       release: { released.value = $0 }, schedule: { scheduled = $0 })
        #expect(result)
        #expect(released.value == nil)
        scheduled?()
        #expect(released.value == 73)
    }

    @Test func failedWakeDoesNotReleaseOrSchedule() {
        var scheduled = false
        let released = Record(false)
        let result = DisplayPower.wake(declare: { _ in IOReturn(-1) },
                                       release: { _ in released.value = true }, schedule: { _ in scheduled = true })
        #expect(!result)
        #expect(!scheduled)
        #expect(!released.value)
    }

    @Test func displaySleepAndLockProbesReadInjectedSystemState() {
        #expect(DisplayPower.anyDisplayAsleep(onlineDisplays: { [1, 2] }, isAsleep: { $0 == 2 }))
        #expect(!DisplayPower.anyDisplayAsleep(onlineDisplays: { [1, 2] }, isAsleep: { _ in false }))
        #expect(!DisplayPower.anyDisplayAsleep(onlineDisplays: { [] }, isAsleep: { _ in true }))

        #expect(DisplayPower.isScreenLocked(sessionDictionary: { ["CGSSessionScreenIsLocked": NSNumber(value: true)] }))
        #expect(!DisplayPower.isScreenLocked(sessionDictionary: { ["CGSSessionScreenIsLocked": NSNumber(value: false)] }))
        #expect(!DisplayPower.isScreenLocked(sessionDictionary: { nil }))
    }

    @Test func parsesScreenLockPolicyFromSysadminctlOutput() {
        #expect(DisplayPower.ScreenLockPolicy.parse(sysadminctlOutput: "2026-12-03 sysadminctl[1:2] screenLock is off\n") == .off)
        #expect(DisplayPower.ScreenLockPolicy.off.label == "Off")

        #expect(DisplayPower.ScreenLockPolicy.parse(sysadminctlOutput: "2026-12-03 sysadminctl[1:2] screenLock delay is immediate\n") == .immediate)
        #expect(DisplayPower.ScreenLockPolicy.immediate.label == "Immediate")

        #expect(DisplayPower.ScreenLockPolicy.parse(sysadminctlOutput: "screenLock delay is 5 seconds\n") == .delay(seconds: 5))
        #expect(DisplayPower.ScreenLockPolicy.delay(seconds: 5).label == "5 sec")

        #expect(DisplayPower.ScreenLockPolicy.parse(sysadminctlOutput: "screenLock delay is 300 seconds\n") == .delay(seconds: 300))
        #expect(DisplayPower.ScreenLockPolicy.delay(seconds: 300).label == "5 min")

        #expect(DisplayPower.ScreenLockPolicy.parse(sysadminctlOutput: "screenLock delay is 1 hour\n") == .delay(seconds: 3600))
        #expect(DisplayPower.ScreenLockPolicy.delay(seconds: 3600).label == "1 hr")

        #expect(DisplayPower.ScreenLockPolicy.parse(sysadminctlOutput: "unexpected output") == .unknown)
        #expect(DisplayPower.ScreenLockPolicy.unknown.label == "System Settings")
    }

    @Test func networkWakeInfoAndMacFormatting() {
        let pmsetEnabled = """
        System-wide power settings:
        Currently in use:
         standby              1
         womp                 1
         displaysleep         10
        """
        let info = DisplayPower.NetworkWakeInfo.current(
            pmsetOutput: { pmsetEnabled },
            macAddress: { "aa:bb:cc:dd:ee:ff" },
            bonjourName: { "living-room-mac.local" }
        )
        #expect(info == .init(wakeForNetworkAccess: true, macAddress: "aa:bb:cc:dd:ee:ff", bonjourName: "living-room-mac.local"))

        let disabled = DisplayPower.NetworkWakeInfo.current(
            pmsetOutput: { " womp 0\n" },
            macAddress: { nil },
            bonjourName: { nil }
        )
        #expect(disabled == .init(wakeForNetworkAccess: false, macAddress: nil, bonjourName: nil))

        let missing = DisplayPower.NetworkWakeInfo.current(
            pmsetOutput: { nil },
            macAddress: { nil },
            bonjourName: { nil }
        )
        #expect(missing == .init(wakeForNetworkAccess: nil, macAddress: nil, bonjourName: nil))

        #expect(LAN.formatMACAddress([0x00, 0x1a, 0x2b, 0x3c, 0x4d, 0x5e]) == "00:1a:2b:3c:4d:5e")
        #expect(LAN.formatMACAddress([0, 0, 0, 0, 0, 0]) == nil)
        #expect(LAN.formatMACAddress([0xaa, 0xbb]) == nil)
    }
}
