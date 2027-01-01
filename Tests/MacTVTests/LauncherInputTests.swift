import AppKit
import Foundation
import Testing
@testable import MacTV

/// The Mac's keyboard and mouse wheel on the home screen and its sheets.
@Suite @MainActor
struct LauncherInputTests {
    private func withInput(_ body: (TVController, LauncherInput) throws -> Void) throws {
        _ = NSApplication.shared
        let suite = "launcher-input-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        AudioCoordinator.readVolume = { VolumeLevel(level: 50, muted: false) }
        let tv = TVController(library: AppLibrary(folder: folder), browserPreferences: BrowserPreferences(defaults: defaults),
                              services: AppServices(preferences: Preferences(defaults: defaults)))
        try body(tv, LauncherInput(tv: tv))
    }

    private func key(_ code: CGKeyCode, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = [],
                     type: NSEvent.EventType = .keyDown, repeating: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: repeating, keyCode: code)!
    }

    private func wheel(_ notches: Int32) -> NSEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: notches, wheel2: 0, wheel3: 0)
        return NSEvent(cgEvent: event!)!
    }

    @Test func arrowsMoveFocus() throws {
        try withInput { tv, input in
            tv.setFocus(.app(0))
            // Arrow keys always report these two modifiers.
            #expect(input.handle(key(KeyCode.right, "", [.numericPad, .function])))
            #expect(tv.focus == .app(1))
            #expect(input.handle(key(KeyCode.left)))
            #expect(tv.focus == .app(0))
        }
    }

    @Test func shortcutsAndOtherKeysReachTheMenuBar() throws {
        try withInput { tv, input in
            tv.setFocus(.app(0))
            #expect(!input.handle(key(KeyCode.right, "", .command)))
            #expect(!input.handle(key(0, "a")))
            #expect(tv.focus == .app(0))
        }
    }

    @Test func aWheelNotchMovesOnceThenPauses() throws {
        try withInput { tv, input in
            tv.setFocus(.app(0))
            #expect(input.handle(wheel(-1)))
            #expect(tv.focus == .app(tv.columns))
            #expect(input.handle(wheel(1)))
            #expect(tv.focus == .app(tv.columns), "One scroll doesn't run through several rows")
        }
    }

    @Test func sheetsScrollThemselves() throws {
        try withInput { tv, input in
            tv.openSettings()
            #expect(!input.handle(wheel(-1)))
        }
    }

    @Test func typingGoesToTheAddAppSheet() throws {
        try withInput { tv, input in
            tv.adder = AppAdder(tab: .website, row: 1)
            for letter in ["a", "B", " "] { #expect(input.handle(key(0, letter, letter == "B" ? .shift : []))) }
            #expect(tv.adder?.address.hasPrefix("aB") == true)
            let typed = try #require(tv.adder?.address)
            #expect(input.handle(key(KeyCode.delete, "\u{7f}")))
            #expect(tv.adder?.address == String(typed.dropLast()))
            #expect(input.handle(key(KeyCode.escape, "\u{1b}")))
            #expect(tv.adder == nil)
        }
    }

    @Test func aKeyThatWakesTheScreenSaverDoesNothingElse() throws {
        try withInput { tv, input in
            tv.setFocus(.app(0))
            tv.showScreensaver()
            #expect(input.handle(key(KeyCode.right)))
            #expect(tv.focus == .app(0))
            #expect(!tv.screensaver)
        }
    }
}
