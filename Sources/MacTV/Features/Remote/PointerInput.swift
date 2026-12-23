import AppKit

@MainActor
enum SystemPointer {
    private static var clickState: (point: CGPoint, time: TimeInterval, count: Int64)?

    static var isAllowed: Bool { CGPreflightPostEventAccess() }

    @discardableResult
    static func openPermissionSettings() -> Bool {
        if isAllowed { return true }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }

    static func handle(_ command: RemoteCommand) {
        guard isAllowed, let cursor = CGEvent(source: nil)?.location else { return }
        switch command {
        case .pointer(let dx, let dy):
            guard dx.isFinite, dy.isFinite else { return }
            let requested = CGPoint(x: cursor.x + max(-1000, min(1000, dx)),
                                    y: cursor.y + max(-1000, min(1000, dy)))
            let displays = NSScreen.screens.map { CGDisplayBounds($0.displayID) }
            let destination = destination(for: requested, from: cursor, displays: displays)
            guard destination != cursor, let event = mouse(.mouseMoved, at: destination) else { return }
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64((destination.x - cursor.x).rounded()))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64((destination.y - cursor.y).rounded()))
            NSCursor.setHiddenUntilMouseMoves(false)
            event.post(tap: .cghidEventTap)
        case .click:
            guard let down = mouse(.leftMouseDown, at: cursor), let up = mouse(.leftMouseUp, at: cursor) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let count: Int64
            if let last = clickState, now - last.time <= NSEvent.doubleClickInterval,
               hypot(cursor.x - last.point.x, cursor.y - last.point.y) <= 4 {
                count = last.count + 1
            } else {
                count = 1
            }
            clickState = (cursor, now, count)
            for event in [down, up] {
                event.setIntegerValueField(.mouseEventClickState, value: count)
                event.post(tap: .cghidEventTap)
            }
        case .scroll(let dy):
            guard dy.isFinite, dy != 0,
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: Int32(max(-1000, min(1000, -dy))), wheel2: 0, wheel3: 0)
            else { return }
            event.location = cursor
            event.post(tap: .cghidEventTap)
        default: break
        }
    }

    /// Cross onto an adjacent display, or stop at the edge when the next point is in a gap.
    static func destination(for point: CGPoint, from cursor: CGPoint, displays: [CGRect]) -> CGPoint {
        if displays.contains(where: { $0.contains(point) }) { return point }
        guard let display = displays.first(where: { $0.contains(cursor) }) else { return cursor }
        return CGPoint(x: min(max(display.minX, point.x), display.maxX - 1),
                       y: min(max(display.minY, point.y), display.maxY - 1))
    }

    private static func mouse(_ type: CGEventType, at point: CGPoint) -> CGEvent? {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    }
}

// Without the macOS pointer: the touchpad as a pointer in Mac TV's own window.
extension TVController {
    /// The window the player is in: Mac TV's, or WebKit's while a site is full screen.
    var playerWindow: NSWindow? { webView?.window ?? window }

    func movePointer(dx: Double, dy: Double) {
        guard let window = playerWindow, let bounds = window.contentView?.bounds else { return }
        var point = pointer ?? CGPoint(x: bounds.midX, y: bounds.midY)
        point.x = min(max(point.x + dx, 0), bounds.width - 1)
        point.y = min(max(point.y - dy, 0), bounds.height - 1)
        pointer = point

        let onScreen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: primaryHeight - onScreen.y))
        NSCursor.setHiddenUntilMouseMoves(false)
        postMouse(.mouseMoved, at: point)
    }

    func clickPointer() {
        guard let window = playerWindow, let bounds = window.contentView?.bounds else { return }
        let point = pointer ?? CGPoint(x: bounds.midX, y: bounds.midY)
        postMouse(.leftMouseDown, at: point)
        postMouse(.leftMouseUp, at: point)
    }

    private func postMouse(_ type: NSEvent.EventType, at point: CGPoint) {
        guard let window = playerWindow, let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1,
            pressure: type == .leftMouseDown ? 1 : 0)
        else { return }
        window.sendEvent(event)
    }
}

extension TVController {
    // MARK: Keys for Mac apps and Steam games

    func forwardToFrontApp(_ command: RemoteCommand) {
        let code: CGKeyCode
        switch command {
        case .move(.left): code = 123
        case .move(.right): code = 124
        case .move(.down): code = 125
        case .move(.up): code = 126
        case .select: code = 36
        case .back: code = 53
        case .playPause: code = 49
        case .deleteBackward: code = 51
        case .text(let text):
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            for character in text {
                var units = Array(String(character).utf16)
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    event.postToPid(pid)
                }
            }
            return
        default: return
        }
        SystemControl.postKeyToFrontApp(code)
    }
}
