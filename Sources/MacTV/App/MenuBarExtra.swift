import AppKit
import Observation

/// Mac TV's icon in the menu bar: a menu of the things people reach for while using the Mac for
/// something else. Shown only when it's turned on in Settings › App Icon.
@MainActor
final class MenuBarExtra: NSObject, NSMenuDelegate {
    private let tv: TVController
    private(set) var item: NSStatusItem?
    private var visibility: NSKeyValueObservation?

    init(tv: TVController) {
        self.tv = tv
    }

    /// Follows the setting, wherever it's changed.
    func start() {
        let shown = withObservationTracking { tv.preferences.showInMenuBar } onChange: { [weak self] in
            Task { @MainActor in self?.start() }
        }
        shown ? show() : hide()
    }

    private func show() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "MacTV"
        item.button?.image = Self.icon
        item.button?.toolTip = "Mac TV"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        // ⌘-dragging it out of the menu bar turns the setting off too.
        item.behavior = .removalAllowed
        item.isVisible = true
        visibility = item.observe(\.isVisible, options: .new) { [weak self] _, change in
            guard change.newValue == false else { return }
            MainActor.assumeIsolated { self?.tv.preferences.showInMenuBar = false }
        }
        self.item = item
    }

    private func hide() {
        visibility = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    // MARK: Menu

    /// Filled as it opens, so it always shows how things are.
    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        if let title = tv.playingTitle {
            menu.addItem(.sectionHeader(title: title))
            add(String(localized: "Play/Pause"), #selector(playPause), to: menu)
            menu.addItem(.separator())
        }
        add(String(localized: "Open Mac TV"), #selector(open), to: menu)
        add(String(localized: "Show Phone Remote Code"), #selector(showCode), enabled: tv.canOpenSheets, to: menu)
        menu.addItem(.separator())
        let timer = add(String(localized: "Sleep Timer"), nil, to: menu)
        timer.submenu = sleepTimerMenu()
        add(String(localized: "Keep Mac Awake"), #selector(toggleKeepAwake), on: tv.keepMacAwake, to: menu)
        add(String(localized: "Turn Screen Off"), #selector(turnScreenOff), to: menu)
        menu.addItem(.separator())
        add(String(localized: "Settings…"), #selector(openSettings), key: ",", enabled: tv.canOpenSheets, to: menu)
        let quit = add(String(localized: "Quit Mac TV"), #selector(NSApplication.terminate(_:)), key: "q", to: menu)
        quit.target = NSApplication.shared
    }

    private func sleepTimerMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if tv.sleepMinutesLeft > 0 {
            menu.addItem(.sectionHeader(title: String(localized: "\(tv.sleepMinutesLeft) min left")))
        }
        for minutes in TVController.sleepTimerSteps {
            let title = minutes == 0 ? String(localized: "Off") : String(localized: "\(minutes) minutes")
            add(title, #selector(setSleepTimer), on: minutes == tv.sleepTimerStep, to: menu).tag = minutes
        }
        return menu
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector?, key: String = "", on: Bool = false, enabled: Bool = true,
                     to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        item.state = on ? .on : .off
        item.isEnabled = enabled
        return item
    }

    // MARK: Actions

    @objc private func playPause() { tv.handle(.playPause) }
    @objc private func open() { tv.bringToFront() }
    @objc private func showCode() { tv.openSheetFromMenu { $0.pairing = true } }
    @objc private func setSleepTimer(_ sender: NSMenuItem) { tv.setSleepTimer(minutes: sender.tag) }
    @objc private func toggleKeepAwake() { tv.keepMacAwake.toggle() }
    @objc private func turnScreenOff() { SystemControl.displayOff() }
    @objc private func openSettings() { tv.openSettingsFromMenu() }

    // MARK: Icon

    /// The remote from Mac TV's app icon (Assets/AppIcon.icon), as a template macOS colours for the menu bar.
    static let icon: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { bounds in
            // The app icon's own shapes, on its 1024-point canvas.
            let canvas: CGFloat = 1024, height: CGFloat = 664, drawn: CGFloat = 15.5
            let remote = NSBezierPath(roundedRect: NSRect(x: 362, y: 152, width: 300, height: 720), xRadius: 150, yRadius: 150)
            remote.appendOval(in: NSRect(x: 425, y: 215, width: 174, height: 174))
            remote.appendRoundedRect(NSRect(x: 474.5, y: 436, width: 75, height: 208), xRadius: 37.5, yRadius: 37.5)
            remote.windingRule = .evenOdd
            let transform = NSAffineTransform()
            transform.translateX(by: bounds.midX, yBy: bounds.midY)
            transform.scale(by: drawn / height)
            transform.rotate(byDegrees: 30)
            transform.translateX(by: -canvas / 2, yBy: -canvas / 2)
            transform.transform(remote).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Mac TV"
        return image
    }()
}

extension TVController {
    /// Settings and the pairing code open over Home and Movies. While something plays or opens they'd have
    /// nowhere to go but over Home, which would stop it; and setup and "Who's watching?" come first.
    var canOpenSheets: Bool {
        mode == .launcher && !playbackCoordinator.isAnyPlaybackActive && launchCover == nil
            && sheets.top?.dismissible ?? true
    }

    /// Brings Mac TV forward and opens one sheet, in place of any that's open.
    func openSheetFromMenu(_ open: (TVController) -> Void) {
        guard canOpenSheets else { return }
        bringToFront()
        _ = noteActivity()
        sheets.closeDismissible()
        open(self)
    }

    func openSettingsFromMenu() { openSheetFromMenu { $0.openSettings() } }

    /// What's playing in Mac TV's own players: a film's title, or the service.
    var playingTitle: String? {
        switch mode {
        case .movie: moviePlayer?.movie.displayTitle
        case .player(let service): service.name
        case .launcher: nil
        }
    }
}
