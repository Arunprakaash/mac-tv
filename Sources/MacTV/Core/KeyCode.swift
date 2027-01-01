import Carbon.HIToolbox
import CoreGraphics

/// The Mac keyboard keys Mac TV reads and sends, by the names the SDK gives them.
enum KeyCode {
    static let left = CGKeyCode(kVK_LeftArrow)
    static let right = CGKeyCode(kVK_RightArrow)
    static let down = CGKeyCode(kVK_DownArrow)
    static let up = CGKeyCode(kVK_UpArrow)
    static let enter = CGKeyCode(kVK_Return)
    static let keypadEnter = CGKeyCode(kVK_ANSI_KeypadEnter)
    static let space = CGKeyCode(kVK_Space)
    static let tab = CGKeyCode(kVK_Tab)
    static let escape = CGKeyCode(kVK_Escape)
    static let delete = CGKeyCode(kVK_Delete)
    static let f = CGKeyCode(kVK_ANSI_F)

    static let arrows: Set<CGKeyCode> = [left, right, down, up]
    /// The keys that press the focused item.
    static let select: Set<CGKeyCode> = [enter, keypadEnter, space]
}

extension RemoteCommand {
    /// The key that does this in most Mac apps and games.
    var keyCode: CGKeyCode? {
        switch self {
        case .move(.left): KeyCode.left
        case .move(.right): KeyCode.right
        case .move(.down): KeyCode.down
        case .move(.up): KeyCode.up
        case .select: KeyCode.enter
        case .back: KeyCode.escape
        case .playPause: KeyCode.space
        case .deleteBackward: KeyCode.delete
        default: nil
        }
    }
}
