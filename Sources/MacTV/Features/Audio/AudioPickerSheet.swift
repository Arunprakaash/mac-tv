import SwiftUI

/// Where sound plays, how loud it is and how loud Mac TV's own sounds are.
struct AudioPickerSheet: View {
    let tv: TVController
    @Namespace private var focusSpace

    private var audio: AudioCoordinator { tv.audioCoordinator }
    private var feedback: Feedback { tv.feedback }

    var body: some View {
        let panel = tv.audioPicker ?? AudioPickerPanel()
        let volumeRow = audio.devices.count
        let soundsRow = volumeRow + 1

        VStack(alignment: .leading, spacing: 22) {
            Text("Audio Output").font(.tv(.title3, emphasized: true))

            Text("Choose where sound plays from this Mac. Connect AirPods in System Settings › Bluetooth.")
                .font(.tv(.caption1))
                .foregroundStyle(.white.opacity(0.7))

            VStack(spacing: 12) {
                if audio.devices.isEmpty {
                    Text("No audio output devices found")
                        .font(.tv(.callout))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity, minHeight: 80)
                }
                ForEach(Array(audio.devices.enumerated()), id: \.element.id) { index, device in
                    deviceRow(device, focused: panel.row == index)
                }
            }

            slider("Volume", level: audio.currentVolume.level, muted: audio.currentVolume.muted, row: volumeRow, panel: panel,
                   toggleMute: audio.toggleMute, change: audio.dragVolume)
            slider("Navigation Sounds", level: feedback.volumePercent, muted: feedback.isMuted, row: soundsRow, panel: panel,
                   toggleMute: feedback.toggleMute, change: feedback.setVolumePercent)

            InputHintsBar(tv: tv, set: hints(panel.row, volumeRow: volumeRow, soundsRow: soundsRow))
        }
        .tvSheet(width: 828)
        .animation(Motion.focus, value: panel)
    }

    private func deviceRow(_ device: AudioOutputDevice, focused: Bool) -> some View {
        HStack(spacing: 18) {
            Image(systemName: device.symbol)
                .font(.symbol(.medium, weight: .medium))
                .frame(width: 40)
            Text(device.name)
                .font(.tv(.callout, emphasized: device.isDefault))
                .lineLimit(1)
            Spacer(minLength: 12)
            if device.isDefault {
                Image(systemName: "checkmark").font(.symbol(.small))
            }
        }
        .focusRow(focused: focused, in: focusSpace)
        .tvButton(focused: focused) { audio.selectDevice(device) }
    }

    private func slider(_ title: LocalizedStringResource, level: Int?, muted: Bool, row: Int, panel: AudioPickerPanel,
                        toggleMute: @escaping () -> Void, change: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.tv(.caption1, emphasized: true))
                .foregroundStyle(.white.opacity(0.75))
                .accessibilityHidden(true)
            LevelSlider(title: title, level: level, muted: muted, focused: panel.row == row,
                        select: { tv.audioPicker?.row = row }, toggleMute: toggleMute, change: change)
        }
    }

    private func hints(_ row: Int, volumeRow: Int, soundsRow: Int) -> HintSet {
        switch row {
        case volumeRow: .custom([.moveHorizontal("Volume"), .select("Mute"), .back("Close")])
        case soundsRow: .custom([.moveHorizontal("Sound effects"), .select("Mute"), .back("Close")])
        default: .custom([.moveVertical("Choose"), .select("Select output"), .back("Close")])
        }
    }
}
