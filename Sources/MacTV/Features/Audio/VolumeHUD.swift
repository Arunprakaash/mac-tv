import SwiftUI

/// Apple TV's volume indicator: a glass capsule with the speaker and the level.
struct VolumeHUD: View {
    let volume: VolumeLevel

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: SpeakerSymbol.name(level: volume.level, muted: volume.muted))
                .font(.symbol(.medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40)
            if let level = volume.level {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white)
                            .frame(width: geo.size.width * CGFloat(volume.muted ? 0 : level) / 100)
                    }
                }
                .frame(width: 260, height: 8)
            } else {
                Text("Volume is set on the TV").font(.tv(.caption2))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28)
        .frame(height: 72)
        .animation(Motion.press, value: volume)
        .tvGlass(in: Capsule())
    }
}
