import CoreGraphics
import Foundation
import IOKit.pwr_mgt

/// Reports nearby user activity to power management without injecting input into an app,
/// and inspects macOS display sleep, Lock Screen, password-on-wake, and network wake state.
enum DisplayPower {
    typealias Declare = (inout IOPMAssertionID) -> IOReturn
    typealias Release = @Sendable (IOPMAssertionID) -> Void
    typealias Schedule = (@escaping @Sendable () -> Void) -> Void

    enum ScreenLockPolicy: Equatable, Sendable {
        case off
        case immediate
        case delay(seconds: Int)
        case unknown

        var label: String {
            switch self {
            case .off: return String(localized: "Off")
            case .immediate: return String(localized: "Immediate")
            case .delay(let seconds):
                if seconds >= 3600, seconds % 3600 == 0 {
                    return String(localized: "\(seconds / 3600) hr")
                }
                if seconds >= 60, seconds % 60 == 0 {
                    return String(localized: "\(seconds / 60) min")
                }
                return String(localized: "\(seconds) sec")
            case .unknown: return String(localized: "System Settings")
            }
        }

        static func current(
            sysadminctlOutput: () -> String? = { readScreenLockStatus() }
        ) -> ScreenLockPolicy {
            guard let output = sysadminctlOutput() else { return .unknown }
            return parse(sysadminctlOutput: output)
        }

        /// Parses the output of `sysadminctl -screenLock status`.
        static func parse(sysadminctlOutput: String) -> ScreenLockPolicy {
            let lower = sysadminctlOutput.lowercased()
            if lower.contains("screenlock is off") {
                return .off
            }
            if lower.contains("screenlock delay is immediate") {
                return .immediate
            }
            guard let range = lower.range(of: "screenlock delay is ") else {
                return .unknown
            }
            let tail = lower[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = tail.split(whereSeparator: \.isWhitespace)
            guard let first = tokens.first, let count = Int(first), count >= 0 else {
                return .unknown
            }
            if count == 0 { return .immediate }
            let unit = tokens.dropFirst().first.map(String.init) ?? "seconds"
            if unit.hasPrefix("hour") { return .delay(seconds: count * 3600) }
            if unit.hasPrefix("min") { return .delay(seconds: count * 60) }
            return .delay(seconds: count)
        }

        private static func readScreenLockStatus() -> String? {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/sysadminctl")
            process.arguments = ["-screenLock", "status"]
            process.standardOutput = pipe
            process.standardError = pipe
            return DisplayPower.run(process, output: pipe)
        }
    }

    /// Runs a short system tool and returns what it printed, or nil if it fails or takes over two
    /// seconds: these are read from the remote's state, so a stuck tool mustn't hold up the app.
    static func run(_ process: Process, output pipe: Pipe, timeout: TimeInterval = 2) -> String? {
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }

    struct NetworkWakeInfo: Equatable, Sendable {
        /// Whether macOS "Wake for network access" is enabled, or nil if power settings can't be read.
        let wakeForNetworkAccess: Bool?
        let macAddress: String?
        let bonjourName: String?

        static func current(
            pmsetOutput: () -> String? = { readPMSet() },
            macAddress: () -> String? = { LAN.primaryMACAddress() },
            bonjourName: () -> String? = { LAN.bonjourName() }
        ) -> NetworkWakeInfo {
            let womp = pmsetOutput().flatMap(parseWakeOnLAN(pmsetOutput:))
            return NetworkWakeInfo(
                wakeForNetworkAccess: womp,
                macAddress: macAddress(),
                bonjourName: bonjourName()
            )
        }

        static func parseWakeOnLAN(pmsetOutput: String) -> Bool? {
            for line in pmsetOutput.split(whereSeparator: \.isNewline) {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2, parts[0] == "womp", let value = Int(parts[1]) {
                    return value != 0
                }
            }
            return nil
        }

        private static func readPMSet() -> String? {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["-g"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            return DisplayPower.run(process, output: pipe)
        }
    }

    /// Success means macOS accepted the request, not that an external display powered on.
    /// This wakes sleeping displays and promotes a Dark Wake to a Full Wake.
    /// The short-lived assertion is released after the wake request has had time to propagate.
    @discardableResult
    static func wake(
        declare: Declare = { assertion in
            IOPMAssertionDeclareUserActivity("Mac TV remote display wake" as CFString, kIOPMUserActiveLocal, &assertion)
        },
        release: @escaping Release = { _ = IOPMAssertionRelease($0) },
        schedule: Schedule = { action in DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: action) }
    ) -> Bool {
        var assertion: IOPMAssertionID = 0
        guard declare(&assertion) == kIOReturnSuccess else { return false }
        let acquired = assertion
        schedule { release(acquired) }
        return true
    }

    /// True when at least one online display is asleep.
    static func anyDisplayAsleep(
        onlineDisplays: () -> [CGDirectDisplayID] = {
            var count: UInt32 = 0
            var displays = [CGDirectDisplayID](repeating: 0, count: 16)
            guard CGGetOnlineDisplayList(16, &displays, &count) == .success else { return [] }
            return Array(displays.prefix(Int(count)))
        },
        isAsleep: (CGDirectDisplayID) -> Bool = { CGDisplayIsAsleep($0) != 0 }
    ) -> Bool {
        let displays = onlineDisplays()
        guard !displays.isEmpty else { return false }
        return displays.contains(where: isAsleep)
    }

    /// True while macOS is showing the Lock Screen or Login Window for this GUI session.
    static func isScreenLocked(
        sessionDictionary: () -> [String: Any]? = {
            CGSessionCopyCurrentDictionary() as? [String: Any]
        }
    ) -> Bool {
        guard let session = sessionDictionary() else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }
}
