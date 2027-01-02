# Contributing to Mac TV

Thanks for helping. Bug reports and ideas go to [GitHub issues](https://github.com/Arunprakaash/mac-tv/issues); security problems to [SECURITY.md](SECURITY.md).

## Pull requests

- Keep each pull request to one change, and describe what it does and how you checked it.
- `main` is protected: the **macos** check (Swift tests and the universal build) must pass.
- Match the surrounding code and the Apple TV look: Liquid Glass only over real content, a white platter for focus, the `Font.tv` type scale, and SF Symbols in one colour.
- Settings and Arrange Apps rows are one line: a title and, on the right, a value, switch, chevron or buttons. No second line under the title. Control Center tiles keep their status line.
- Mac TV opens official services only. Don't add, suggest or document sites that host pirated content.
- Analytics events live only in `Analytics.swift`. Never send what anyone watches, titles, addresses, file names or profile names.

## Build from source

Needs the Swift toolchain (Command Line Tools is enough) on macOS 14 or later.

```bash
./build.sh                       # builds "build/Mac TV.app" (Apple silicon and Intel)
open "build/Mac TV.app"
./scripts/make-dmg.sh            # builds build/MacTV-<version>.dmg (asks once to let your terminal control Finder, to lay out its window)
swift scripts/make-dmg-background.swift   # redraws the DMG window's background (variants sheet.png shows all designs)
./scripts/make-signing-cert.sh   # once: a local signing certificate, so macOS keeps permissions across builds
node scripts/make-app-icons.cjs  # redraws every app icon (needs Xcode 26 or later, and Chrome or Brave)
```

- `MACTV_BUILD_DIR` keeps the build database off a cloud-synced drive; the app still lands in `build`.
- `MACTV_DATA_DIR` points Mac TV at a separate data folder for isolated UI checks. Normally sign-ins and apps live in `~/Library/Application Support/Mac TV`.
- `./scripts/notarize.sh` signs, notarizes and staples with `MACTV_DEVELOPER_ID` and `MACTV_NOTARY_PROFILE` (the publisher's Apple Developer credentials).

## Tests and checks

```bash
swift test --disable-xctest              # Swift tests (Swift 6 or newer)
node Tests/WebPlayback/bridge.test.cjs   # web player bridge
node Tests/WebPlayback/touchpad.test.cjs # phone touchpad transport
node Tests/WebPlayback/stillmouse.test.cjs # which mouse moves reach a website
node Tests/WebPlayback/address.test.cjs  # phone website address entry
node Tests/WebPlayback/players.test.cjs  # phone website player choices
node Tests/WebPlayback/transport.test.cjs # phone request deadlines and queues
node Tests/WebPlayback/reconnect.test.cjs # phone finding the Mac at another address
node Tests/WebPlayback/wake.test.cjs     # phone display wake and Lock Screen settings
MACTV_LIVE_REMOTE_TEST=1 swift test --filter RemoteReconnectLive   # the whole move in WebKit; needs a network and Bonjour
node Tests/WebPlayback/localization.test.cjs # phone text is translated
node Tests/WebPlayback/layout.test.cjs    # phone layout (needs Chrome or Brave, or BROWSER_BIN); MACTV_LANGUAGE=zh-Hans for Chinese
node Tests/WebPlayback/states.test.cjs    # every state of the phone remote, on four phones (same browser needs)
node Tests/WebPlayback/flows.test.cjs     # phone remote used with real touches (same browser needs)
MACTV_PERF=1 swift test -c release -Xswiftc -enable-testing --filter PerformanceProbe   # how long the home screen takes to answer a press
```

Some Swift 6.4 Command Line Tools installs have a [TestingMacros loading issue](https://github.com/swiftlang/swift-build/issues/1870). If the plugin is reported missing:

```bash
swift test --disable-xctest -Xswiftc -load-plugin-library \
  -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

A Swift test that needs files uses `withFolder` or `TestFolder`, and its own `Preferences`, so it never touches yours.

Built-in checks, run on the app's binary:

- `--diagnostics` prints the diagnostics report (the one Settings › About copies).
- `--selftest-drm` prints the DRM systems available.
- `--open-website <url>` opens a page in the website player at launch.
- `--selftest-brave <url>` opens and closes a test Brave window, and checks input if Accessibility is allowed.
- `--fullscreen-test <bundleID>` opens an app and puts it in full screen, as Mac TV does with a game.
- `--movie-probe <file> [frame.jpg]` prints what Mac TV makes of a video file, and saves the frame a poster would use.
- `--setup` shows first-run setup again.
- `--export-tiles <folder>` renders the dock tiles, `--export-home <folder>` the home screen, Settings and setup, and `--export-sounds <folder>` the interface sounds.
- `--steam-games` lists the Steam games found, and `--steam-tile <appID> <file.png>` renders one's tile.
- `--seed-steam-shelf` adds five well-known Steam games (and their Top Shelf art) to your home screen for artwork checks; they need not be installed, and stay until you remove them.
- `--export-remote <file.png> [apps|controls]` renders the phone remote. Needs Mac TV running and `MACTV_REMOTE_CODE` set to its current pairing PIN.

## Project layout

One Swift package, one app target, organised by feature:

- `Sources/MacTV/App`: the entry point and `AppDelegate`, `LauncherInput` (the Mac's keyboard, trackpad and mouse), `CommandLineTools` (the checks above), `TVController` (the app's state and input routing), `SheetStack` (which sheets are open, and which is on top), `Notices` (toasts, the volume indicator and controller banners), the menu bar (`MainMenu`, and `MenuBarExtra`, its optional icon), TV mode, and `RootView`.
- `Sources/MacTV/Core`: app-wide services with no screen of their own: `Preferences` (every setting), `KnownApp` (the other apps Mac TV knows, by bundle ID), `KeyCode`, `Accessibility` (moving and pressing things in other apps), system controls, sounds, logging and the diagnostics report, analytics and updates.
- `Sources/MacTV/DesignSystem`: the Apple TV look shared by every screen: type scale, Liquid Glass and motion (`Glass.swift`), corner radii, margins and colours (`Theme.swift`), buttons, rows, sheets and sliders (`Controls.swift`), and the TV canvas.
- `Sources/MacTV/Features/<Feature>`: everything one feature needs, kept together: its model, its `TVController` extension and its views. Home, Playback, Casting, Movies, Remote, Display, Audio, Controllers, Screen Saver, Settings, Profiles and Games.

The phone remote is ordinary web files in `Features/Remote/Page` (`remote.html`, `remote.css`, `remote.js`), bundled as a package resource and served as one page with the stylesheet and script inline. The web tests read the same files.

App-wide services (preferences, the movie library, Jellyfin, network shares, updates, Top Shelf, sounds) come in through `AppServices` and are held by `TVController`; feature code uses `tv.movieLibrary` and the like rather than `.shared`, so tests can hand in their own. The package builds in the Swift 6 language mode, so the compiler checks thread safety.

A feature with state of its own keeps it in an `@Observable` coordinator (`PlaybackCoordinator`, `RemoteCoordinator`, `DisplayCoordinator`, `AudioCoordinator`, `CastCoordinator`, `IdleCoordinator`), rather than in `TVController`. A feature uses Core and DesignSystem freely, and reaches other features only through `TVController`. New code goes in the folder of the feature it belongs to; something two features need moves to Core or DesignSystem.

State uses Observation (`@Observable`), not `ObservableObject`: a view then redraws only for the properties it reads, so pass objects as plain `let`s. Mark timers, callbacks, caches and other things no view shows `@ObservationIgnored`. A property that reads the system or a file tells Observation itself, with `access(keyPath:)` and `withMutation(keyPath:)`.

Screens take sizes, colours and controls from DesignSystem rather than typing their own, and everything that can be clicked is a real `Button` with a label for VoiceOver (`tvButton`). Glass stays on controls over content, never on other glass, and neighbouring glass shares one `GlassGroup`.

`Sources/AppIcons` lists the app icons, for the app and for `Sources/DockTile`, the Dock tile plug-in that keeps the chosen one in the Dock while Mac TV is closed. To add one: draw a scene in `scripts/app-icons/scenes.html`, run `scripts/make-app-icons.cjs`, and add its case to `AppIcon` and its name in `AppIconSettings.swift`.

## Translations

Mac TV shows the first of the Mac's languages it has, else English. English text stays in the code and is the key into `Localization/Localizable.xcstrings`, which you can edit in Xcode.

- **Text in code:** SwiftUI's `Text("…")` and the key hints translate by themselves. A plain `String` needs `String(localized: "…")`. Use `Text(verbatim:)` for names that aren't ours, like a controller's or a display's. For counts, write `"\(count) folders"` and add the plural in the catalog, not `count == 1 ? "" : "s"`.
- **After changing any text:** run `scripts/update-strings.sh`. It adds what's new, drops what's gone, keeps the rest, and lists what still needs translating. `LocalizationTests` fails until every language has every string.
- **A new language:** add it to the catalog in Xcode and translate everything in it.
- **Checking the fit:** `build/Mac\ TV.app/Contents/MacOS/MacTV --export-home <folder> -AppleLanguages "(zh-Hans)"` renders every Settings page.
- **Use Apple's words** for things macOS and tvOS already name, such as 程序坞 for the dock.
- **The phone remote** follows the Mac's language and has its own catalog, `Remote.xcstrings`. Plain text in `remote.html` is picked up by itself; in `remote.js` use `t('Remove {0}?', name)`. Messages from the Mac come from the app's catalog, already translated.

## How some parts work

- **Phone remote:** a web page Mac TV serves only to local and private-network phones (Tailscale included), with limits on connections, request size and time. On the home network its QR code uses the Mac's Bonjour name (`name.local`), which survives the IP changing while the Mac sleeps, with the IP shown to type instead; the server keeps the same port across sleep; and an open remote that stops getting answers moves to another of the Mac's addresses, carrying its key in the URL fragment. Cross-origin requests are allowed only from the Mac's own addresses. Trusted and guest phones scan separate rotating codes, exchanged for a per-device credential stored hashed on the Mac. Guests get playback controls only and expire after 24 hours. On a paired trusted phone, Touchpad (in the remote's Settings) uses the macOS pointer and needs Accessibility permission. It's plain HTTP, so use a trusted network or Tailscale, and never expose its port publicly.
- **IINA:** Mac TV starts its own IINA window on the TV display and controls it over a private mpv socket (in a 0700 temporary folder), so commands work whatever app is in front. Home and Quit close only that window. Placing the window needs Accessibility.
- **Screen wake:** `POST /wake`, "Wake screen" and remote/controller presses declare local user activity (`IOPMAssertionDeclareUserActivity`), which wakes sleeping displays and promotes a macOS Dark Wake to a Full Wake. The remote listener advertises `_mactv._tcp` over Bonjour so macOS "Wake for network access" (with a Bonjour Sleep Proxy or Ethernet Wake-on-LAN) can wake a sleeping Mac for incoming phone requests, and Settings shows the Mac's network-wake status and primary MAC address. Mac TV detects when macOS is on the Lock Screen (`CGSSessionScreenIsLocked`) and reads the current password-on-wake delay (`sysadminctl -screenLock status`). Because macOS blocks apps from unlocking the Lock Screen, Settings > Power (on the TV and phone remote) includes a shortcut to macOS Lock Screen settings so users on a dedicated TV Mac can turn off password protection after display sleep if they choose.
- **Browser player:** `BrowserSession` opens the site in a Chromium browser's app mode (`--app=<url>`, no tabs or toolbar), finds that window with Accessibility, sends browser commands to it and watches it with an AX observer, so closing it returns to Mac TV. It needs Accessibility (Device Control and Data Access on macOS 27), not Automation. Auto-skip, auto-next and the playback check apply only to the built-in player.
- **YouTube casting:** `DIALDiscovery.swift` answers SSDP `M-SEARCH` multicast packets for `urn:dial-multiscreen-org:service:dial:1` on local IPv4 interfaces, and `DIALServer.swift` serves `/dd.xml`, `/apps/YouTube`, `/apps/YouTube/dial_data`, and `DELETE /apps/YouTube/run` to private-network peers only (needs Local Network permission). When a phone taps Mac TV in the YouTube app, `POST /apps/YouTube` launches `youtube.com/tv` in Mac TV's built-in player with `pairingCode` and `additionalDataUrl` pointing at localhost so `youtube.com/tv` can post its `screenId` without mixed-content blocking and sync its `mdx-device-id` UUID. YouTube links pasted in the phone remote open in YouTube's TV interface (`youtube.com/tv#/watch?v=...`) or desktop watch URL in an external browser.
- **Network shares:** `NetworkShares.swift` mounts SMB shares with NetFS (no macOS dialogs), keeps passwords in the Keychain under its own label, and reconnects at launch, after waking, when the network returns and every two minutes. Movies keeps an offline share's films (and where you stopped) in `offline.json` until it's back.
- **Jellyfin:** `Jellyfin.swift` signs in with `AuthenticateByName` and keeps only the token in the Keychain. Its movies and episodes join Movies with `jellyfin://<server>/<item>` paths. `PlaybackInfo` with a device profile picks direct play (MP4/MOV with H.264 or HEVC) or Jellyfin's HLS, which `AVPlayback` opens. Progress goes back through `/Sessions/Playing`, and a film that's also a file on this Mac shows once, as the file.
- **Updates:** `Updater.swift` reads the latest GitHub release, at launch and daily. With automatic updates on, it downloads straight away and installs only while Mac TV is idle (screen saver up, or screen off at home with nothing playing). Installing mounts the release's `.dmg`, checks the app inside satisfies the running app's designated requirement (same identifier and signing certificate), swaps it in and relaunches. So releases must be tagged `vX.Y`, carry a `.dmg`, and be signed with the same certificate as the builds people have, or the update is refused.
- **Tiles:** generated from any square app icon (`TileArt.swift`): the background is read, the logo found and sized, and the background extended to 5:3.
- **Top Shelf:** daily lists from [TVmaze](https://www.tvmaze.com) (CC BY-SA) and Apple's public music charts.
