import AppKit

/// The icons Mac TV can wear in the Dock: the same remote in different scenes. Finder always shows
/// the main one, which is part of the app's signature.
public enum AppIcon: String, CaseIterable, Sendable {
    case clicker
    case mono
    case testCard = "test-card"
    case lateNight = "late-night"
    case velvet
    case walnut
    case noSignal = "no-signal"
    case goldenHour = "golden-hour"
    case desertMoon = "desert-moon"

    /// Mac TV's own icon, which macOS draws itself so it follows the Mac's light, dark or tinted style.
    public static let main = AppIcon.clicker

    /// Where the choice is saved in Mac TV's UserDefaults.
    public static let preferenceKey = "appIcon"

    /// Posted to other processes with the new icon's raw value as its object.
    public static let changed = Notification.Name("local.couch.tv.appIconChanged")

    /// The icon saved as `name`, or the main one when there's none, or it's from another version.
    public init(saved name: String?) {
        self = name.flatMap(AppIcon.init(rawValue:)) ?? .main
    }

    /// Its picture, from Mac TV's own resources.
    public func picture(in app: Bundle) -> NSImage? {
        app.url(forResource: rawValue, withExtension: "png", subdirectory: "AppIcons").flatMap(NSImage.init(contentsOf:))
    }

    /// The picture to put in the Dock; nil leaves the main icon to macOS.
    public func dockPicture(in app: Bundle) -> NSImage? {
        self == .main ? nil : picture(in: app)
    }
}
