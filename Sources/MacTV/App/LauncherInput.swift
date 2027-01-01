import AppKit

/// The Mac's own keyboard, trackpad and mouse on Mac TV's screens. Arrows, Return and Escape drive
/// the home screen, scrolling moves between the Top Shelf, the dock and the grid, and typing goes to
/// whichever sheet takes text. In a website player, keys go to the page.
@MainActor
final class LauncherInput {
    /// How far fingers travel for the first move of a swipe, and for each one after it.
    private static let firstSwipe: CGFloat = 28, nextSwipe: CGFloat = 70
    /// A mouse wheel moves by whole notches.
    private static let wheelNotch: CGFloat = 1
    /// The pause after each move, so one swipe doesn't run through several rows.
    private static let scrollPause: TimeInterval = 0.32
    /// Less than this is the pointer being nudged, not moved.
    private static let pointerNudge: CGFloat = 0.5

    private let tv: TVController
    private weak var window: NSWindow?
    private var monitor: Any?

    private var scrolled: CGFloat = 0
    private var scrollReadyAt = Date.distantPast
    private var movedInSwipe = false

    init(tv: TVController) { self.tv = tv }

    func start(in window: NSWindow) {
        self.window = window
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .scrollWheel, .keyDown, .keyUp]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return handle(event) ? nil : event
        }
    }

    /// Whether Mac TV used the event; the rest carry on to the window.
    func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .mouseMoved, .leftMouseDown: pointer(event)
        case .scrollWheel: scroll(event)
        case .keyDown: keyDown(event)
        case .keyUp: keyUp(event)
        default: false
        }
    }

    // MARK: Pointer and scrolling

    /// Any pointer input counts as activity; a click that only wakes the screen saver goes no further.
    private func pointer(_ event: NSEvent) -> Bool {
        let woke = tv.noteActivity()
        if event.type == .mouseMoved, max(abs(event.deltaX), abs(event.deltaY)) > Self.pointerNudge {
            tv.suppressHover = false
        }
        return woke && event.type == .leftMouseDown
    }

    private func scroll(_ event: NSEvent) -> Bool {
        if tv.noteActivity() { return true }
        // Sheets scroll their own lists, except the audio picker: scrolling there moves through its rows.
        guard tv.mode == .launcher, tv.activeSheet == nil || tv.activeSheet == .audioPicker else { return false }
        tv.suppressHover = true

        if !event.phase.isDisjoint(with: [.began, .ended, .cancelled]) {
            scrolled = 0
            movedInSwipe = false
        }
        // One move per swipe: ignore momentum, and pause briefly after each move.
        guard event.momentumPhase.isEmpty, Date() >= scrollReadyAt else { return true }

        let isTrackpad = event.hasPreciseScrollingDeltas || !event.phase.isEmpty
        let needed: CGFloat
        if isTrackpad {
            scrolled += event.scrollingDeltaY
            needed = movedInSwipe ? Self.nextSwipe : Self.firstSwipe
        } else {
            scrolled += event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY
            needed = Self.wheelNotch
        }
        guard abs(scrolled) >= needed else { return true }
        // Content follows the fingers: swiping up reveals what's below.
        tv.handle(.move(scrolled < 0 ? .down : .up), from: .trackpad)
        scrolled = 0
        movedInSwipe = isTrackpad
        scrollReadyAt = Date().addingTimeInterval(Self.scrollPause)
        return true
    }

    // MARK: Keyboard

    private func keyDown(_ event: NSEvent) -> Bool {
        if tv.noteActivity() { return true }
        guard tv.mode == .launcher || tv.mode == .movie else { return false }
        if takesText, type(event) { return true }
        guard Self.modifiers(of: event).isEmpty else { return false }
        switch event.keyCode {
        case KeyCode.left: tv.handle(.move(.left))
        case KeyCode.right: tv.handle(.move(.right))
        case KeyCode.down: tv.handle(.move(.down))
        case KeyCode.up: tv.handle(.move(.up))
        case KeyCode.escape: tv.handle(.back)
        case let key where KeyCode.select.contains(key):
            // Hold-to-remove needs one Down + Up; key repeat would re-fire Select and its click sound.
            if !event.isARepeat { tv.handle(tv.organizer != nil ? .selectDown : .select) }
        default: return false
        }
        return true
    }

    private func keyUp(_ event: NSEvent) -> Bool {
        guard tv.mode == .launcher, tv.organizer != nil, Self.modifiers(of: event).isEmpty,
              KeyCode.select.contains(event.keyCode) else { return false }
        tv.handle(.selectUp)
        return true
    }

    /// Adding an app, naming a profile and adding a network share take typing.
    private var takesText: Bool {
        tv.adder != nil || tv.profilePicker?.naming != nil || tv.movies?.shareForm != nil
    }

    /// Letters, Space, Delete and ⌘V, for the sheet's fields. The keys that move around are left alone.
    private func type(_ event: NSEvent) -> Bool {
        let modifiers = Self.modifiers(of: event)
        if modifiers == [.command], event.charactersIgnoringModifiers == "v",
           let pasted = NSPasteboard.general.string(forType: .string) {
            tv.handle(.text(pasted))
            return true
        }
        if modifiers.isEmpty, event.keyCode == KeyCode.delete {
            tv.handle(.deleteBackward)
            return true
        }
        let navigation = KeyCode.arrows.union([KeyCode.enter, KeyCode.keypadEnter, KeyCode.escape])
        guard !navigation.contains(event.keyCode), modifiers.subtracting(.shift).isEmpty,
              let typed = event.characters, !typed.isEmpty,
              !typed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        tv.handle(.text(typed))
        return true
    }

    /// The modifiers held down, without the ones arrow keys always report.
    private static func modifiers(of event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
    }
}
