import AppIcons
import AppKit

/// Keeps the chosen icon in the Dock while Mac TV is closed. The Dock loads this from
/// `Mac TV.app/Contents/PlugIns` when Mac TV is kept in the Dock; an open Mac TV sets its own.
@objc(DockTilePlugIn) @MainActor
final class DockTilePlugIn: NSObject, @preconcurrency NSDockTilePlugIn {
    private var tile: NSDockTile?

    func setDockTile(_ dockTile: NSDockTile?) {
        DistributedNotificationCenter.default().removeObserver(self)
        tile = dockTile
        guard dockTile != nil else { return }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(iconChanged), name: AppIcon.changed, object: nil, suspensionBehavior: .deliverImmediately)
        show(AppIcon(saved: savedName))
    }

    @objc private func iconChanged(_ notification: Notification) {
        show(AppIcon(saved: notification.object as? String))
    }

    private func show(_ icon: AppIcon) {
        guard let tile, let app else { return }
        tile.contentView = icon.dockPicture(in: app).map { NSImageView(image: $0) }
        tile.display()
    }

    /// Mac TV, which this is inside of.
    private var app: Bundle? {
        let contents = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: contents.deletingLastPathComponent())
    }

    private var savedName: String? {
        guard let id = app?.bundleIdentifier else { return nil }
        return UserDefaults(suiteName: id)?.string(forKey: AppIcon.preferenceKey)
    }
}
