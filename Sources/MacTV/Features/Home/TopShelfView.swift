import AppKit
import SwiftUI

/// The focused app's picture across the screen. Moving up from the dock brings up Open. Nothing about what
/// was watched ever shows here.
struct TopShelf: View {
    let tv: TVController
    let expanded: Bool
    @Environment(\.canvasSize) private var canvas

    var body: some View {
        let service = tv.shelfService
        ZStack(alignment: .topLeading) {
            if tv.shelfCount > 0 {
                Group {
                    if Self.usesHeroReel(service) {
                        ShelfArt(tv: tv, service: service, expanded: expanded).modifier(RunsSteamReel())
                    } else {
                        ShelfArt(tv: tv, service: service, expanded: expanded)
                    }
                }
                .id(service.id)
                .transition(Motion.dissolve)
                // Apart from the art, so the words never fade through the picture that replaces it.
                ShelfCaption(tv: tv, service: service, expanded: expanded)
            }
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
    }

    static func usesHeroReel(_ service: Service) -> Bool {
        if case .steam(let appID) = service.kind, appID == SteamLibrary.bigPicture.appID { return true }
        return false
    }
}

/// Runs the Best of Year controller reel while Steam Big Picture is on the Top Shelf, and only then (#21).
private struct RunsSteamReel: ViewModifier {
    private var reel: SteamChartHeroReel { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .animation(reduceMotion ? nil : Motion.artwork, value: reel.appID)
            .onAppear { reel.start(animate: !reduceMotion) }
            .onDisappear { reel.pause() }
    }
}

/// The picture the Top Shelf shows for an app, if it has one.
@MainActor
private struct ShelfPicture {
    enum Style {
        /// The app's own tile, redrawn to fill the screen.
        case tile
        /// A Steam game's library art.
        case game
        /// Posters and album covers, which sit on the right.
        case cover
        /// A frame from a show or film, which fills the screen.
        case still
    }

    let id: String
    let image: NSImage
    let style: Style

    /// The app's own art is the base layer, so it can't be lost under a stale show.
    var isAppArt: Bool { style == .tile || style == .game }

    static func current(for service: Service, in tv: TVController) -> ShelfPicture? {
        switch service.kind {
        case .app, .addApp, .settings:
            // No show mix (#18 / #29).
            return Icons.shelfArt(for: service).map { ShelfPicture(id: "\(service.id)-shelf", image: $0, style: .tile) }
        case .steam:
            if let game = game(for: service, in: tv) { return game }
        case .movies:
            let shelf = tv.movieLibrary.shelf
            if !shelf.isEmpty {
                let pick = shelf[tv.topShelf.turn % shelf.count]
                let portrait = pick.image.size.height > pick.image.size.width
                return ShelfPicture(id: pick.path, image: pick.image, style: portrait ? .cover : .still)
            }
        default: break
        }
        guard let show = tv.topShelf.currentShow(for: service), let image = tv.topShelf.image(for: show.id) else { return nil }
        return ShelfPicture(id: String(show.id), image: image, style: show.square ? .cover : .still)
    }

    /// Big Picture's reel, the game's store screenshot or library hero, else its dock tile. It comes before the
    /// shows every app without its own get, which would otherwise always cover it.
    private static func game(for service: Service, in tv: TVController) -> ShelfPicture? {
        if TopShelf.usesHeroReel(service) {
            let reel = SteamChartHeroReel.shared
            if let image = reel.image { return ShelfPicture(id: reel.appID, image: image, style: .game) }
        } else if let hero = SteamShelfArt.image(at: tv.library.heroFile(for: service.id)) {
            return ShelfPicture(id: "\(service.id)-hero", image: hero, style: .game)
        }
        return Icons.tile(for: service).map { ShelfPicture(id: "\(service.id)-tile", image: $0, style: .game) }
    }
}

/// An app's picture, or its colours without one, shaded so the words and the dock read over it.
private struct ShelfArt: View {
    let tv: TVController
    let service: Service
    let expanded: Bool
    @Environment(\.canvasSize) private var canvas

    var body: some View {
        let picture = ShelfPicture.current(for: service, in: tv)
        ZStack {
            if let picture, picture.isAppArt {
                AppArtBackdrop(image: picture.image)
                    .frame(width: canvas.width, height: canvas.height)
                    .clipped()
                    .id(picture.id)
                    .transition(Motion.dissolve)
            } else {
                // Stored accent only: no icon decode on redraw (#18).
                Artwork(accent: service.accent, deep: service.deep)
                    .frame(width: canvas.width, height: canvas.height)
                    .clipped()
            }
            // Popular shows on this app, cross-fading one to the next, like Apple TV's Top Shelf.
            if let picture, !picture.isAppArt {
                if picture.style == .cover {
                    AlbumBackdrop(image: picture.image)
                        .id(picture.id)
                        .transition(Motion.dissolve)
                        // One on its way out stays over the colours, or they'd flash between covers.
                        .zIndex(1)
                } else {
                    // One view for every show: it cross-fades to the next picture itself, in Core Animation.
                    ShowBackdrop(image: picture.image, since: tv.topShelf.turnStarted)
                }
            }
            shading(plain: picture == nil || picture?.style == .tile, hasPicture: picture != nil)
                .zIndex(2)
        }
    }

    /// A soft wash from the left for the name, and one from the bottom for the dock or buttons.
    @ViewBuilder
    private func shading(plain: Bool, hasPicture: Bool) -> some View {
        LinearGradient(stops: [.init(color: .black.opacity(expanded ? 0.8 : plain ? 0.55 : 0.18), location: 0),
                               .init(color: .black.opacity(expanded ? 0.4 : 0.15), location: 0.4),
                               .init(color: .clear, location: 0.65)],
                       startPoint: .leading, endPoint: .trailing)
        LinearGradient(stops: [.init(color: .clear, location: 0.45),
                               .init(color: .black.opacity(plain ? 0.75 : 0.85), location: 1)],
                       startPoint: .top, endPoint: .bottom)
        if hasPicture {
            LinearGradient(colors: [.black.opacity(0.25), .clear], startPoint: .top, endPoint: .center)
        }
    }
}

/// The app's name when it has no picture to carry it, and the expanded banner's buttons.
private struct ShelfCaption: View {
    let tv: TVController
    let service: Service
    let expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if ShelfPicture.current(for: service, in: tv) == nil {
                Text(service.name)
                    .font(.tv(.title1, emphasized: true))
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                    .id(service.id)
                    .transition(Motion.swap)
            }
            if expanded {
                buttons
                    .padding(.top, 20)
                    .tvGlassTransition()
            }
        }
        .frame(width: 1100, alignment: .leading)
        .padding(.leading, Inset.screen)
        .frame(maxHeight: .infinity, alignment: expanded ? .bottomLeading : .topLeading)
        .padding(.top, Inset.screen)
        .padding(.bottom, 110)
    }

    private var buttons: some View {
        let searches = tv.topShelf.searchURL(for: service) != nil
        return HStack(spacing: 18) {
            if searches {
                button(0, String(localized: "Search in \(service.name)"), systemImage: "magnifyingglass")
            }
            button(searches ? 1 : 0, String(localized: "Open \(service.name)"), systemImage: "arrow.up.right")
        }
    }

    private func button(_ index: Int, _ title: String, systemImage: String) -> some View {
        ShelfButton(title: title, systemImage: systemImage, focused: tv.focus == .shelf(index)) {
            tv.setFocus(.shelf(index))
            tv.activateShelf(index)
        }
    }
}

/// Full-bleed Steam art via a layer (SwiftUI `Image(nsImage:)` was unreliable for some Steam PNGs).
struct AppArtBackdrop: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.contentsGravity = .resizeAspectFill
        view.layer?.contents = Self.bitmap(image)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        // SwiftUI updates the view on every redraw; a new picture gets a new view (its id changes).
        guard let bitmap = Self.bitmap(image), view.layer?.contents as AnyObject? !== bitmap else { return }
        view.layer?.contents = bitmap
    }

    private static func bitmap(_ image: NSImage) -> CGImage? {
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cg }
        guard let rep = image.bitmap else { return nil }
        return rep.cgImage
    }
}

/// tvOS buttons: glass at rest, white with dark text when focused.
struct ShelfButton: View {
    let title: String
    var systemImage: String? = nil
    let focused: Bool
    /// Glass over artwork, like the Top Shelf; a plain platter on a frosted sheet, where glass has nothing to refract.
    var glass = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.tv(.callout, emphasized: true))
            .padding(.horizontal, 38)
            .frame(height: 72)
            .focusInk(focused)
            .background {
                if !glass { Capsule().fill(.white.opacity(0.12)) }
            }
            .focusPlatter(Capsule(), focused: focused, glass: glass)
            .scaleEffect(focused ? 1.08 : 1)
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 14)
            .animation(Motion.focus, value: focused)
        }
        .buttonStyle(.plain)
    }
}

/// A still in the app's own colours, behind the Top Shelf and its cards. Pictures of what you
/// played aren't shown on the home screen.
struct Artwork: View {
    let accent: String
    let deep: String

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: deep), Color(hex: "#050608")], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(hex: accent).opacity(0.8), Color(hex: accent).opacity(0.2), .clear],
                           center: UnitPoint(x: 0.74, y: 0.28), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Color(hex: accent).opacity(0.36), .clear],
                           center: UnitPoint(x: 0.56, y: 0.62), startRadius: 0, endRadius: 420)
        }
    }
}

// MARK: Settings › Remote
