import AppKit
import CoreAudio

/// An audio output endpoint (AirPods, TV HDMI, built-in speakers, etc.).
struct AudioOutputDevice: Identifiable, Equatable, Hashable {
    let id: AudioDeviceID
    let name: String
    let transport: UInt32
    let isDefault: Bool

    /// Maps transport type and device name to the appropriate tvOS SF Symbol.
    var symbol: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") || lower.contains("headphone") { return "headphones" }

        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeHDMI, 0x64707274 /* 'dprt' DisplayPort */:
            return "tv.fill"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        default:
            return "speaker.wave.2.fill"
        }
    }
}

/// The TV's audio output picker sheet state.
struct AudioPickerPanel: Equatable {
    var row = 0
}

/// Manages system audio output endpoints and monitors device route changes via CoreAudio.
@MainActor
@Observable
final class AudioCoordinator {
    @ObservationIgnored weak var tv: TVController?

    private(set) var devices: [AudioOutputDevice] = []
    private(set) var currentDevice: AudioOutputDevice?

    @ObservationIgnored nonisolated(unsafe) private var defaultListenerBlock: AudioObjectPropertyListenerBlock?
    @ObservationIgnored nonisolated(unsafe) private var devicesListenerBlock: AudioObjectPropertyListenerBlock?

    @ObservationIgnored nonisolated(unsafe) private var defaultAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    @ObservationIgnored nonisolated(unsafe) private var devicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    init(tv: TVController? = nil) {
        self.tv = tv
        refreshDevices()
        startListening()
    }

    deinit {
        stopListening()
    }

    // MARK: - CoreAudio Device Querying

    func refreshDevices() {
        let defaultID = defaultOutputDeviceID()
        var newDevices: [AudioOutputDevice] = []

        for id in allAudioDeviceIDs() {
            guard hasOutputStreams(id), !isHidden(id) else { continue }
            // Apps get a private "CADefaultDeviceAggregate-<pid>" device that isn't a real output.
            guard let name = deviceName(id), !name.hasPrefix("CADefaultDeviceAggregate") else { continue }
            let transport = transportType(id)
            let isCurrent = (id == defaultID)

            let device = AudioOutputDevice(
                id: id,
                name: name,
                transport: transport,
                isDefault: isCurrent
            )
            newDevices.append(device)
        }

        // The sliders sit under the devices: keep focus on the same slider as the list changes.
        if let row = tv?.audioPicker?.row {
            let moved = row >= devices.count ? row + newDevices.count - devices.count : row
            tv?.audioPicker?.row = max(0, min(moved, newDevices.count + 1))
        }
        self.devices = newDevices
        self.currentDevice = newDevices.first(where: { $0.id == defaultID })
        refreshVolume()
    }

    // MARK: - Volume Controls

    private(set) var currentVolume = VolumeLevel(level: nil, muted: false)

    /// Reads the Mac's volume. Tests swap it out, so they don't depend on the Mac's sound hardware.
    static var readVolume: () -> VolumeLevel = SystemControl.volume

    func refreshVolume() {
        currentVolume = Self.readVolume()
    }

    func setVolume(_ level: Int) {
        currentVolume = SystemControl.setVolume(to: level)
        tv?.showVolume(currentVolume)
    }

    /// A drag sets the volume only when the level changes.
    func dragVolume(to level: Int) {
        guard level != currentVolume.level || currentVolume.muted else { return }
        setVolume(level)
    }

    func stepVolume(by delta: Int) {
        currentVolume = SystemControl.changeVolume(by: delta)
        tv?.showVolume(currentVolume)
    }

    func toggleMute() {
        currentVolume = SystemControl.toggleMute()
        tv?.showVolume(currentVolume)
    }

    func selectDevice(_ device: AudioOutputDevice) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var targetID = device.id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &targetID
        )

        guard status == noErr else {
            Log.audio.error("Couldn't switch audio output: \(status, privacy: .public)")
            return
        }
        Log.audio.notice("Audio output switched to a \(DiagnosticReport.transportName(device.transport), privacy: .public) device")
        refreshDevices()
        refreshVolume()
        tv?.showToast(String(localized: "Audio: \(device.name)"))
    }

    // MARK: - Real-Time CoreAudio Listeners

    private func startListening() {
        let defaultBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshDevices() }
        }
        self.defaultListenerBlock = defaultBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddress,
            DispatchQueue.main,
            defaultBlock
        )

        let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshDevices() }
        }
        self.devicesListenerBlock = devicesBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            DispatchQueue.main,
            devicesBlock
        )
    }

    nonisolated private func stopListening() {
        if let block = defaultListenerBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddress,
                DispatchQueue.main,
                block
            )
        }
        if let block = devicesListenerBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                DispatchQueue.main,
                block
            )
        }
    }

    // MARK: - Low-Level Helpers

    private func defaultOutputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    private func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids)
        return ids
    }

    private func hasOutputStreams(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size)
        return size > 0
    }

    /// Aggregate and helper devices macOS keeps out of its own sound menu.
    private func isHidden(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &hidden)
        return status == noErr && hidden != 0
    }

    private func deviceName(_ id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &cfName)
        guard status == noErr, let name = cfName?.takeRetainedValue() as String? else { return nil }
        return name
    }

    private func transportType(_ id: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport)
        return transport
    }
}

extension TVController {
    func openAudioPicker() {
        audioCoordinator.refreshVolume()
        let currentIndex = audioDevices.firstIndex(where: { $0.isDefault }) ?? 0
        audioPicker = AudioPickerPanel(row: currentIndex)
    }

    func handleAudioPicker(_ command: RemoteCommand) {
        guard var panel = audioPicker else { return }
        let masterSliderRow = audioDevices.count
        let soundSliderRow = audioDevices.count + 1
        let maxRow = soundSliderRow

        switch command {
        case .back:
            audioPicker = nil
            return
        case .move(.up):
            panel.row = max(0, panel.row - 1)
        case .move(.down):
            panel.row = min(maxRow, panel.row + 1)
        case .move(.left):
            if panel.row == masterSliderRow {
                audioCoordinator.stepVolume(by: -5)
                return
            } else if panel.row == soundSliderRow {
                feedback.stepVolume(by: -0.05)
                return
            }
        case .move(.right):
            if panel.row == masterSliderRow {
                audioCoordinator.stepVolume(by: 5)
                return
            } else if panel.row == soundSliderRow {
                feedback.stepVolume(by: 0.05)
                return
            }
        case .select:
            if panel.row == masterSliderRow {
                audioCoordinator.toggleMute()
                return
            } else if panel.row == soundSliderRow {
                feedback.toggleMute()
                return
            } else if audioDevices.indices.contains(panel.row) {
                audioCoordinator.selectDevice(audioDevices[panel.row])
                return
            }
        case .volume(let delta):
            audioCoordinator.stepVolume(by: delta)
            return
        case .mute:
            audioCoordinator.toggleMute()
            return
        default:
            break
        }
        audioPicker = panel
    }
}
