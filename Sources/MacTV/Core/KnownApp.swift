import AppKit

/// The other Mac apps Mac TV knows by name, each by its bundle ID.
enum KnownApp: String {
    case iina = "com.colliderli.iina"
    case vlc = "org.videolan.vlc"
    case safari = "com.apple.Safari"
    case brave = "com.brave.Browser"
    case steam = "com.valvesoftware.steam"

    var bundleID: String { rawValue }

    /// Where it's installed, if it is.
    var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    var isInstalled: Bool { url != nil }

    /// The open copy, if there is one.
    var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    /// Whether an app is this one or one of its helpers: Steam's window belongs to
    /// `com.valvesoftware.steam.helper`, for example.
    func includes(_ app: NSRunningApplication?) -> Bool {
        guard let id = app?.bundleIdentifier else { return false }
        return id == bundleID || id.hasPrefix(familyPrefix)
    }

    /// The bundle ID without the app's own name: "com.valvesoftware.".
    private var familyPrefix: String {
        bundleID.split(separator: ".").dropLast().joined(separator: ".") + "."
    }
}
