import AppKit

// `--lid-guard <pid>`: the helper that restores lid sleep once Mac TV exits (see LidSleep).
if let parent = LaunchArguments.current.value(after: "--lid-guard").flatMap({ pid_t($0) }) {
    LidSleep.runGuard(parent: parent)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
