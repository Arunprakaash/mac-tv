import AppKit
import ApplicationServices

/// Permission to move and press things in other apps.
enum Accessibility {
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Whether it's allowed, with macOS asking the viewer if it isn't yet.
    static func isAllowedAfterAsking() -> Bool {
        // The SDK's `kAXTrustedCheckOptionPrompt`, whose global isn't safe to read from Swift 6.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Puts an app in front even when macOS would leave it behind.
    static func bringToFront(pid: pid_t) {
        AXUIElementCreateApplication(pid).set(kAXFrontmostAttribute, to: true)
    }
}

/// Typed reading and writing of another app's windows and buttons. Values an app doesn't have, or
/// gives in another type, read as nil.
extension AXUIElement {
    /// Full screen, which the SDK has no constant for.
    static let fullScreenAttribute = "AXFullScreen"

    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }
    func bool(_ attribute: String) -> Bool? { value(attribute) as? Bool }
    func elements(_ attribute: String) -> [AXUIElement] { value(attribute) as? [AXUIElement] ?? [] }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    var windows: [AXUIElement] { elements(kAXWindowsAttribute) }

    /// The window's frame, measured from the top left of the main display.
    var frame: CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard read(kAXPositionAttribute, as: .cgPoint, into: &origin),
              read(kAXSizeAttribute, as: .cgSize, into: &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    var isFullScreen: Bool { bool(Self.fullScreenAttribute) == true }

    var canBeFullScreen: Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, Self.fullScreenAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    @discardableResult
    func set(_ attribute: String, to value: Bool) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value as CFBoolean) == .success
    }

    @discardableResult
    func setFullScreen(_ on: Bool) -> Bool { set(Self.fullScreenAttribute, to: on) }

    @discardableResult
    func move(to origin: CGPoint) -> Bool {
        var origin = origin
        return write(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
    }

    @discardableResult
    func resize(to size: CGSize) -> Bool {
        var size = size
        return write(kAXSizeAttribute, AXValueCreate(.cgSize, &size))
    }

    @discardableResult
    func perform(_ action: String) -> Bool { AXUIElementPerformAction(self, action as CFString) == .success }

    private func read(_ attribute: String, as type: AXValueType, into result: UnsafeMutableRawPointer) -> Bool {
        guard let value = value(attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), type, result)
    }

    private func write(_ attribute: String, _ value: AXValue?) -> Bool {
        guard let value else { return false }
        return AXUIElementSetAttributeValue(self, attribute as CFString, value) == .success
    }
}

extension CGRect {
    /// Turns a rectangle measured from the bottom left of the main display (AppKit) into one
    /// measured from its top left (Accessibility), or back.
    @MainActor var flippedOnScreen: CGRect {
        let height = NSScreen.screens.first?.frame.height ?? maxY
        return CGRect(x: minX, y: height - maxY, width: width, height: self.height)
    }
}

extension CGPoint {
    func isNear(_ other: CGPoint, within distance: CGFloat) -> Bool {
        abs(x - other.x) < distance && abs(y - other.y) < distance
    }
}
