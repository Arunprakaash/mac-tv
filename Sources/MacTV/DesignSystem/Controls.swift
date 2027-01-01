import SwiftUI

/// Draws a control as it is: focus, glass and platters already show its state. Presses settle with `Motion`.
struct TVButtonStyle: ButtonStyle {
    /// The phone remote or a controller pressing it, which SwiftUI doesn't see.
    var pressed = false
    /// Only controls with no focus of their own dip when pressed.
    var dips = false

    /// Deep enough to see from across the room.
    private static let pressedScale = 0.86

    func makeBody(configuration: Configuration) -> some View {
        let down = dips && (pressed || configuration.isPressed)
        configuration.label
            .scaleEffect(down ? Self.pressedScale : 1)
            .animation(Motion.press, value: down)
    }
}

extension View {
    /// Makes a drawn control a real button for the pointer and VoiceOver. Mac TV moves focus itself
    /// (`TVController`), so the system's own focus ring stays out of the way.
    func tvButton(focused: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { contentShape(Rectangle()) }
            .buttonStyle(TVButtonStyle())
            .focusEffectDisabled()
            .accessibilityAddTraits(focused ? .isSelected : [])
    }

    /// A row in a sheet: a quiet fill at rest, and tvOS's white platter with dark text when focused.
    func focusRow(focused: Bool, destructive: Bool = false, height: CGFloat = 66) -> some View {
        modifier(FocusRow(focused: focused, destructive: destructive, height: height))
    }

    /// A sheet on the frosted backdrop: its content in a panel, centred on the canvas. `solid` is for one
    /// drawn straight over a screen, with no backdrop to frost what's behind it.
    func tvSheet(width: CGFloat? = nil, alignment: Alignment = .leading, solid: Bool = false) -> some View {
        modifier(SheetPanel(width: width, alignment: alignment, solid: solid))
    }
}

private struct FocusRow: ViewModifier {
    let focused: Bool
    let destructive: Bool
    let height: CGFloat
    /// The pointer is over it. It brightens a little; focus stays where the remote left it until a click.
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 26)
            .frame(minHeight: height)
            .focusInk(focused && !destructive)
            .background { platter }
            .scaleEffect(focused ? 1.03 : 1)
            .animation(Motion.focus, value: focused)
            .onHover { hovered = $0 }
            .animation(Motion.press, value: hovered)
    }

    /// Each row has its own platter, fading in as the last row's fades out: one gliding between them would
    /// cover both rows' words on the way. It alone casts the shadow: on the whole row, its text would
    /// cast one onto the platter too.
    private var platter: some View {
        let shape = RoundedRectangle.tv(Radius.row)
        return ZStack {
            shape.fill(.white.opacity(hovered ? 0.16 : 0.07))
            shape.fill(destructive ? Color.tvDestructive : .white)
                .shadow(color: .black.opacity(0.4), radius: 20, y: 12)
                .opacity(focused ? 1 : 0)
        }
    }
}

/// What's typed in a field drawn for the TV: the text with a blinking caret after it, or the caret before
/// the placeholder while it's empty. The caret takes no room, so the words never move when it comes or goes.
struct TypedText: View {
    let text: String
    let placeholder: String
    let focused: Bool

    private static let blink: TimeInterval = 0.5
    private static let caret = CGSize(width: 3, height: 34)

    var body: some View {
        let empty = text.isEmpty
        Text(empty ? placeholder : text)
            .opacity(empty ? 0.4 : 1)
            .lineLimit(1)
            .truncationMode(.head)
            .overlay(alignment: empty ? .leading : .trailing) {
                if focused { caret.offset(x: empty ? -Self.caret.width - 2 : Self.caret.width + 2) }
            }
            .focusInk(focused)
    }

    private var caret: some View {
        TimelineView(.periodic(from: .now, by: Self.blink)) { context in
            let visible = Int(context.date.timeIntervalSinceReferenceDate / Self.blink).isMultiple(of: 2)
            Rectangle()
                .frame(width: Self.caret.width, height: Self.caret.height)
                .opacity(visible ? 1 : 0)
        }
    }
}

private struct SheetPanel: ViewModifier {
    let width: CGFloat?
    let alignment: Alignment
    let solid: Bool
    @Environment(\.canvasSize) private var canvas

    func body(content: Content) -> some View {
        content
            .padding(Inset.sheet)
            .frame(width: width, alignment: alignment)
            .background { if solid { RoundedRectangle.tv(Radius.sheet).fill(Color(white: 0.1)) } }
            .tvPanel(in: RoundedRectangle.tv(Radius.sheet))
            .foregroundStyle(.white)
            .frame(width: canvas.width, height: canvas.height)
    }
}

/// An on/off switch drawn like the phone remote's.
struct SettingSwitch: View {
    let on: Bool

    var body: some View {
        Capsule()
            // Mid grey when off, so it shows on a dark row and on the white focus platter alike.
            .fill(on ? Color.tvOn : Color(white: 0.55, opacity: 0.5))
            .frame(width: 64, height: 36)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).frame(width: 28, height: 28).padding(4)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            }
            .animation(Motion.press, value: on)
            .accessibilityElement()
            .accessibilityLabel(Text(on ? "On" : "Off"))
    }
}

/// A sound level as the speaker symbol that shows it.
enum SpeakerSymbol {
    /// `level` is a percentage; nil when the TV sets its own volume.
    static func name(level: Int?, muted: Bool) -> String {
        guard let level else { return "tv" }
        if muted || level == 0 { return "speaker.slash.fill" }
        return level < 34 ? "speaker.wave.1.fill" : level < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// A sound level in a sheet: a mute button, a bar to drag and the percentage.
struct LevelSlider: View {
    let title: LocalizedStringResource
    /// A percentage; nil when the TV sets its own volume.
    let level: Int?
    let muted: Bool
    let focused: Bool
    let select: () -> Void
    let toggleMute: () -> Void
    let change: (Int) -> Void

    /// What a VoiceOver swipe changes it by.
    private static let accessibilityStep = 5

    static func level(at x: CGFloat, width: CGFloat) -> Int {
        Int((max(0, min(1, x / width)) * 100).rounded())
    }

    private var valueText: Text {
        muted ? Text("Muted") : Text("\(level ?? 0)%")
    }

    var body: some View {
        let shape = RoundedRectangle.tv(Radius.row)
        HStack(spacing: 16) {
            Button(action: toggleMute) {
                Image(systemName: SpeakerSymbol.name(level: level, muted: muted))
                    .font(.symbol(.medium, weight: .medium))
                    .frame(width: 36)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)

            if let level {
                bar(level).frame(height: 36)
                valueText
                    .font(.tv(.caption1, emphasized: true))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 80, alignment: .trailing)
                    .foregroundStyle(.white.opacity(focused ? 1 : 0.75))
            } else {
                Text("Volume is set on the TV")
                    .font(.tv(.caption1))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
            }
        }
        .padding(.horizontal, 22)
        .frame(height: 64)
        // Outlined rather than on a white platter, so the bar keeps its contrast.
        .background(.white.opacity(focused ? 0.16 : 0.06), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(focused ? 0.6 : 0), lineWidth: 2))
        .contentShape(shape)
        .scaleEffect(focused ? 1.02 : 1)
        .onTapGesture(perform: select)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            guard let level else { return }
            switch direction {
            case .increment: change(min(100, level + Self.accessibilityStep))
            case .decrement: change(max(0, level - Self.accessibilityStep))
            @unknown default: break
            }
        }
    }

    private func bar(_ level: Int) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(focused ? 0.35 : 0.18))
                Capsule().fill(.white.opacity(focused ? 1 : 0.85))
                    .frame(width: geo.size.width * CGFloat(muted ? 0 : level) / 100)
            }
            .frame(height: 12)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                change(Self.level(at: value.location.x, width: geo.size.width))
            })
        }
    }
}
