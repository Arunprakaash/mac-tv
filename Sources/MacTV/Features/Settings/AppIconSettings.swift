import AppIcons
import SwiftUI

extension AppIcon {
    var title: String {
        switch self {
        case .clicker: String(localized: "Clicker")
        // "Mono" alone is the sound setting, a different word in other languages.
        case .mono: String(localized: "Mono (app icon)", defaultValue: "Mono")
        case .testCard: String(localized: "Test Card")
        case .lateNight: String(localized: "Late Night")
        case .velvet: String(localized: "Velvet")
        case .walnut: String(localized: "Walnut")
        case .noSignal: String(localized: "No Signal")
        case .goldenHour: String(localized: "Golden Hour")
        case .desertMoon: String(localized: "Desert Moon")
        }
    }

    /// Settings shows them in rows of this many.
    static let columns = 3

    /// The icon beside this one in Settings, or itself at the edge.
    func neighbour(_ direction: RemoteCommand.Direction) -> AppIcon {
        let icons = Self.allCases
        let index = icons.firstIndex(of: self) ?? 0
        let next = switch direction {
        case .left: index % Self.columns > 0 ? index - 1 : index
        case .right: index % Self.columns < Self.columns - 1 ? index + 1 : index
        case .up: index - Self.columns
        case .down: index + Self.columns
        }
        return icons.indices.contains(next) ? icons[next] : self
    }

    /// Changes the running app's Dock icon, and tells the plug-in that keeps it there afterwards.
    @MainActor func showInDock() {
        NSApplication.shared.applicationIconImage = dockPicture(in: .main)
        DistributedNotificationCenter.default().postNotificationName(
            Self.changed, object: rawValue, userInfo: nil, deliverImmediately: true)
    }
}

extension TVController {
    var appIcon: AppIcon { AppIcon(saved: preferences.appIcon) }

    func setAppIcon(_ icon: AppIcon) {
        guard icon != appIcon else { return }
        preferences.appIcon = icon == .main ? nil : icon.rawValue
        showAppIcon()
    }

    func moveAppIcon(_ direction: RemoteCommand.Direction) {
        setAppIcon(appIcon.neighbour(direction))
    }

    func showAppIcon() {
        showInDock(appIcon)
    }
}

// MARK: Views

/// An app icon's picture, its shape filling `size`: the margin macOS icons have falls outside.
private struct AppIconPicture: View {
    let icon: AppIcon
    let size: CGFloat

    /// Apple's icon grid: an 824-point shape on a 1024-point canvas.
    private static let canvasPerShape: CGFloat = 1024 / 824
    /// Read once: Settings redraws as the choice moves.
    @MainActor private static let pictures = Dictionary(uniqueKeysWithValues: AppIcon.allCases.compactMap { icon in
        icon.picture(in: .main).map { (icon, $0) }
    })

    var body: some View {
        if let picture = Self.pictures[icon] {
            Image(nsImage: picture).resizable().interpolation(.high)
                .frame(width: size * Self.canvasPerShape, height: size * Self.canvasPerShape)
                .frame(width: size, height: size)
        } else {
            Color.clear.frame(width: size, height: size)
        }
    }
}

/// The chosen icon, large, beside the choices.
struct AppIconHero: View {
    let icon: AppIcon
    let size: CGFloat

    var body: some View {
        AppIconPicture(icon: icon, size: size)
            .id(icon)
            .transition(Motion.swap)
            .animation(Motion.appear, value: icon)
            .accessibilityHidden(true)
    }
}

/// Every app icon in a grid; the arrows choose one.
struct AppIconGallery: View {
    let chosen: AppIcon
    /// The arrows are on the icons, rather than another row of the page.
    let focused: Bool
    let choose: (AppIcon) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: AppIcon.columns), spacing: 16) {
            ForEach(AppIcon.allCases, id: \.self) { icon in
                let selected = icon == chosen
                VStack(spacing: 16) {
                    AppIconPicture(icon: icon, size: 150)
                    Text(verbatim: icon.title).font(.tv(.caption2)).lineLimit(1)
                        .opacity(selected ? 1 : 0.6)
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .background(.white.opacity(selected ? (focused ? 0.2 : 0.07) : 0), in: RoundedRectangle.tv(Radius.card))
                .tvButton(focused: selected) { choose(icon) }
                .accessibilityLabel(icon.title)
            }
        }
        .animation(Motion.focus, value: chosen)
        .animation(Motion.focus, value: focused)
    }
}
