import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import Observation

/// Manages display power assertions, lid sleep overrides, and external screen configuration.
@MainActor
@Observable
final class DisplayCoordinator {
    @ObservationIgnored weak var tv: TVController?
    weak var tvMode: TVMode?

    private let keepAwake = KeepAwake()
    private let macAwake = KeepAwake(kIOPMAssertionTypePreventUserIdleSystemSleep)
    @ObservationIgnored private var powerTimer: Timer?
    @ObservationIgnored private var powerSource: CFRunLoopSource?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var sleepObserver: NSObjectProtocol?
    @ObservationIgnored private var screensObserver: NSObjectProtocol?
    @ObservationIgnored private var lockObserver: NSObjectProtocol?
    @ObservationIgnored private var unlockObserver: NSObjectProtocol?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var lidGuard: Process?
    private static let lowBattery = 20

    private(set) var power = PowerStatus()
    private(set) var lidSleepOff = false
    private(set) var displaysSleeping = false
    private(set) var screenLocked = false
    @ObservationIgnored private var lastDisplayWakeRequest = -Double.infinity

    /// Probes injected in tests so wake and lock handling don't depend on the host Mac's live state.
    @ObservationIgnored var displayWake: () -> Bool = { SystemControl.displayOn() }
    @ObservationIgnored var checkDisplaysAsleep: () -> Bool = { DisplayPower.anyDisplayAsleep() }
    @ObservationIgnored var checkScreenLocked: () -> Bool = { DisplayPower.isScreenLocked() }
    @ObservationIgnored var readScreenLockPolicy: () -> DisplayPower.ScreenLockPolicy = { DisplayPower.ScreenLockPolicy.current() } {
        didSet { screenLockPolicyCache = nil }
    }
    @ObservationIgnored var readNetworkWakeInfo: () -> DisplayPower.NetworkWakeInfo = { DisplayPower.NetworkWakeInfo.current() } {
        didSet { networkWakeCache = nil }
    }
    @ObservationIgnored private var screenLockPolicyCache: (policy: DisplayPower.ScreenLockPolicy, at: Date)?
    @ObservationIgnored private var networkWakeCache: (info: DisplayPower.NetworkWakeInfo, at: Date)?

    private let preferences: Preferences

    init(tv: TVController? = nil, preferences: Preferences = .shared) {
        self.tv = tv
        self.preferences = preferences
    }

    /// Prevent the Mac from sleeping automatically while Mac TV is open so the remote remains responsive.
    var keepMacAwake: Bool {
        get { preferences.keepMacAwake }
        set { preferences.keepMacAwake = newValue; applyPower() }
    }

    /// Keep running with the lid closed even on battery or without a TV connected.
    var lidOverride: Bool {
        get { preferences.lidOverride }
        set { preferences.lidOverride = newValue; applyPower() }
    }

    /// One line for the remote about what closing the lid will do.
    var lidStatus: String {
        if lidSleepOff {
            return power.onAC ? String(localized: "Stays awake with the lid closed. Keep the Mac ventilated.")
                : String(localized: "Stays awake with the lid closed until the battery drops below \(Self.lowBattery)%.")
        }
        if power.closedLidModeReady { return String(localized: "Safe to close the lid: the TV and power are connected.") }
        return String(localized: "Closing the lid sleeps the Mac.")
    }

    func startPowerManagement() {
        applyPower()
        displaysSleeping = checkDisplaysAsleep()
        screenLocked = checkScreenLocked()
        // macOS says when the power source, battery level or displays change, so there's nothing
        // to poll for. Only a lid override needs a timer (`updateLidTimer`).
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let coordinator = Unmanaged<DisplayCoordinator>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { coordinator.refreshPower() }
        }, context)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPower() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteDisplaySleep(true) }
        }
        // Closing the lid with a TV connected switches the built-in display off.
        screensObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPower() }
        }
        let distributed = DistributedNotificationCenter.default()
        lockObserver = distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteScreenLock(true) }
        }
        unlockObserver = distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteScreenLock(false) }
        }
        // Re-read Lock Screen policy when returning from System Settings.
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateSystemCaches() }
        }
    }

    func stopPowerManagement() {
        powerTimer?.invalidate()
        powerTimer = nil
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
        powerSource = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let screensObserver { NotificationCenter.default.removeObserver(screensObserver) }
        if let lockObserver { DistributedNotificationCenter.default().removeObserver(lockObserver) }
        if let unlockObserver { DistributedNotificationCenter.default().removeObserver(unlockObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        macAwake.release()
        if lidSleepOff { releaseLid() }
    }

    func invalidateSystemCaches() {
        withMutation(keyPath: \.screenLockPolicy) { screenLockPolicyCache = nil }
        withMutation(keyPath: \.networkWakeInfo) { networkWakeCache = nil }
        tvMode?.loginItemsMayHaveChanged()
    }

    func refreshPower() {
        // The lock policy and network wake keep their own 30-second caches: refreshPower runs every
        // few seconds with the lid closed, and re-reading them would spawn pmset and sysadminctl each time.
        let now = PowerStatus.current()
        if now != power {
            power = now
        }
        let locked = checkScreenLocked()
        if locked != screenLocked {
            screenLocked = locked
        }
        let asleep = checkDisplaysAsleep()
        if asleep != displaysSleeping {
            displaysSleeping = asleep
        }
        guard lidSleepOff else { return }
        if let reason = lidOverrideStopReason() {
            lidOverride = false
            Log.system.notice("Lid override stopped: \(reason, privacy: .public)")
            tv?.showToast(reason)
        } else {
            LidSleep.setPrevented(true)
        }
    }

    func applyPower() {
        power = PowerStatus.current()
        keepMacAwake ? macAwake.hold(reason: "Mac TV is open, so the phone remote can reach it") : macAwake.release()

        if lidOverride, lidSleepOff == false {
            if let reason = lidOverrideStopReason() {
                preferences.lidOverride = false
                tv?.showToast(reason)
            } else if LidSleep.setPrevented(true) {
                lidSleepOff = true
                lidGuard = LidSleep.startGuard()
            } else {
                preferences.lidOverride = false
                tv?.showToast(String(localized: "This Mac doesn't allow staying awake with the lid closed"))
            }
        } else if !lidOverride, lidSleepOff {
            releaseLid()
        }
        updateLidTimer()
    }

    /// powerd rewrites the lid switch when power or displays change, and at times of its own, so
    /// while lid sleep is off it's set again every few seconds, and the battery and heat checked.
    private func updateLidTimer() {
        if lidSleepOff, powerTimer == nil {
            powerTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPower() }
            }
        } else if !lidSleepOff {
            powerTimer?.invalidate()
            powerTimer = nil
        }
    }

    private func releaseLid() {
        LidSleep.restore()
        lidGuard?.terminate()
        lidGuard = nil
        lidSleepOff = false
    }

    /// Why the lid override has to stop now, if it does: a closed Mac that never sleeps can run
    /// its battery flat or overheat in a bag.
    private func lidOverrideStopReason() -> String? {
        if !power.onAC, let battery = power.battery, battery < Self.lowBattery {
            return String(localized: "Battery low: closing the lid sleeps the Mac again")
        }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return String(localized: "Mac is hot: closing the lid sleeps the Mac again")
        default: return nil
        }
    }

    func noteDisplaySleep(_ sleeping: Bool) {
        displaysSleeping = sleeping
        if sleeping { tv?.screensaverOff() }
    }

    func noteScreenLock(_ locked: Bool) {
        screenLocked = locked
    }

    var effectiveDisplaysSleeping: Bool {
        displaysSleeping || checkDisplaysAsleep()
    }

    var effectiveScreenLocked: Bool {
        screenLocked || checkScreenLocked()
    }

    /// Read from macOS and kept for 30 seconds, so Observation is told by hand when it may have changed.
    var screenLockPolicy: DisplayPower.ScreenLockPolicy {
        access(keyPath: \.screenLockPolicy)
        if let cached = screenLockPolicyCache, Date().timeIntervalSince(cached.at) < 30 {
            return cached.policy
        }
        let policy = readScreenLockPolicy()
        screenLockPolicyCache = (policy, Date())
        return policy
    }

    /// Kept and observed the same way as `screenLockPolicy`.
    var networkWakeInfo: DisplayPower.NetworkWakeInfo {
        access(keyPath: \.networkWakeInfo)
        if let cached = networkWakeCache, Date().timeIntervalSince(cached.at) < 30 {
            return cached.info
        }
        let info = readNetworkWakeInfo()
        networkWakeCache = (info, Date())
        return info
    }

    @discardableResult
    func wakeDisplays(force: Bool = false) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastDisplayWakeRequest < 0.5 { return true }
        if displayWake() {
            lastDisplayWakeRequest = now
            return true
        }
        tv?.showToast(String(localized: "The display wake request failed. Try Wake screen again."))
        return false
    }

    func holdPlaybackKeepAwake(reason: String) {
        keepAwake.hold(reason: reason)
    }

    func releasePlaybackKeepAwake() {
        keepAwake.release()
    }

    var playbackScreen: NSScreen? {
        tvMode?.playbackScreen
            ?? tv?.window?.screen ?? NSScreen.screens.first { CGDisplayIsBuiltin($0.displayID) == 0 }
            ?? NSScreen.main
    }

    func resetPairingFocus() {
        tvMode?.resetPairingFocus()
    }
}

