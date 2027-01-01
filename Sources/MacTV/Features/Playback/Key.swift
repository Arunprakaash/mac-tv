import AppKit

/// A key press delivered to the web view as if typed on the Mac's keyboard.
struct Key {
    let code: UInt16
    let chars: String
    var flags: NSEvent.ModifierFlags = []

    private static func arrow(_ code: UInt16, _ scalar: Int) -> Key {
        Key(code: code, chars: String(UnicodeScalar(UInt32(scalar))!), flags: [.numericPad, .function])
    }

    static let left = arrow(KeyCode.left, NSLeftArrowFunctionKey)
    static let right = arrow(KeyCode.right, NSRightArrowFunctionKey)
    static let down = arrow(KeyCode.down, NSDownArrowFunctionKey)
    static let up = arrow(KeyCode.up, NSUpArrowFunctionKey)
    static let enter = Key(code: KeyCode.enter, chars: "\r")
    static let escape = Key(code: KeyCode.escape, chars: "\u{1b}")
    static let space = Key(code: KeyCode.space, chars: " ")
    static let delete = Key(code: KeyCode.delete, chars: "\u{7f}")

    static func direction(_ d: RemoteCommand.Direction) -> Key {
        switch d {
        case .up: up
        case .down: down
        case .left: left
        case .right: right
        }
    }
}
