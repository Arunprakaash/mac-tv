import AppKit

/// Mac TV's menu bar.
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: String(localized: "Home"), action: #selector(AppDelegate.goHome(_:)), keyEquivalent: "H")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Settings…"), action: #selector(AppDelegate.openSettings(_:)), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Hide Mac TV"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: String(localized: "Quit Mac TV"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: app, title: "Mac TV")

        // Standard editing so ⌘V works in sign-in fields.
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu: edit, title: String(localized: "Edit"))

        let view = NSMenu(title: String(localized: "View"))
        let fullScreen = view.addItem(withTitle: String(localized: "Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        view.addItem(withTitle: String(localized: "Reload Page"), action: #selector(AppDelegate.reloadPage(_:)), keyEquivalent: "r")
        main.addItem(submenu: view, title: String(localized: "View"))

        let window = NSMenu(title: String(localized: "Window"))
        window.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: String(localized: "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        main.addItem(submenu: window, title: String(localized: "Window"))
        NSApp.windowsMenu = window

        let help = NSMenu(title: String(localized: "Help"))
        help.addItem(withTitle: String(localized: "Copy Diagnostics Report"), action: #selector(AppDelegate.copyReport(_:)), keyEquivalent: "")
        help.addItem(withTitle: String(localized: "Report a Bug…"), action: #selector(AppDelegate.reportBug(_:)), keyEquivalent: "")
        main.addItem(submenu: help, title: String(localized: "Help"))
        NSApp.helpMenu = help

        return main
    }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(openSettings(_:)) ? tv.canOpenSheets : true
    }

    @objc func goHome(_ sender: Any?) { tv.handle(.home) }
    @objc func openSettings(_ sender: Any?) { tv.openSettingsFromMenu() }
    @objc func reloadPage(_ sender: Any?) { tv.webView?.reload() }
    @objc func copyReport(_ sender: Any?) { DiagnosticReport.copy(from: tv) }
    @objc func reportBug(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://github.com/Arunprakaash/mac-tv/issues/new?template=bug_report.md")!)
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}
