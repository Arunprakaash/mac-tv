import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// The first external display, falling back to the main one.
    static var tvScreen: NSScreen {
        screens.first { CGDisplayIsBuiltin($0.displayID) == 0 } ?? main ?? screens[0]
    }
}
