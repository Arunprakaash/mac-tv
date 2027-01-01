import SwiftUI

struct AddAppSheet: View {
    let tv: TVController
    let adder: AppAdder
    @Namespace private var tabs

    var body: some View {
        let a = adder
        VStack(alignment: .leading, spacing: 26) {
            Text("Add an app").font(.tv(.title3, emphasized: true))

            HStack(spacing: 6) {
                tab(String(localized: "Website"), .website, a)
                tab(String(localized: "Suggested"), .suggested, a)
                tab(String(localized: "Mac app"), .macApp, a)
                if tv.adderTabs.contains(.steam) { tab("Steam", .steam, a) }
            }
            .padding(6)
            .background(.white.opacity(a.row == 0 ? 0.22 : 0.08), in: Capsule())
            .scaleEffect(a.row == 0 ? 1.03 : 1)
            .animation(Motion.focus, value: a.tab)
            .animation(Motion.focus, value: a.row)
            // The white capsule glides along the tabs, not with the sheet.
            .geometryGroup()

            ZStack(alignment: .topLeading) {
                content(a)
                    .id(a.tab)
                    .transition(Motion.swap)
            }
            // The same height on every tab, so the sheet and its tabs stay put.
            .frame(height: Self.contentHeight, alignment: .top)
            .animation(Motion.focus, value: a.tab)

            Text(a.message ?? footer(for: a))
                .font(.tv(.caption2, emphasized: a.message != nil))
                .foregroundStyle(a.failed ? Color.tvError : .white.opacity(a.message == nil ? 0.55 : 0.9))
            InputHintsBar(tv: tv, set: adderHints(a))
        }
        .tvSheet(width: 1100)
        .avoidsOnScreenKeyboard(tv: tv)
        .task(id: "\(a.tab)-\(a.moreServicesExpanded)") {
            guard a.tab == .suggested else { return }
            await SuggestionIcons.prefetch(tv.adderSuggestions.map(\.service))
        }
    }

    @ViewBuilder private func content(_ a: AppAdder) -> some View {
        switch a.tab {
        case .website:
            VStack(alignment: .leading, spacing: 26) {
                AdderField(label: String(localized: "Website"), text: a.address, placeholder: "e.g. crunchyroll.com", focused: a.row == 1) { set(row: 1) }
                AdderField(label: String(localized: "Name (optional)"), text: a.name, placeholder: String(localized: "Taken from the website"), focused: a.row == 2) { set(row: 2) }
                ShelfButton(title: String(localized: "Add to Home Screen"), systemImage: "plus", focused: a.row == 3, glass: false) {
                    set(row: 3)
                    tv.submitAdder()
                }
            }
        case .suggested:
            suggestedList(a)
        case .macApp:
            VStack(alignment: .leading, spacing: 26) {
                AdderField(label: String(localized: "Search apps on this Mac"), text: a.query, placeholder: String(localized: "Type to filter"), focused: a.row == 1) { set(row: 1) }
                macList(a)
            }
        case .steam:
            steamList(a)
        }
    }

    private func set(row: Int) {
        tv.adder?.row = row
    }

    private func footer(for a: AppAdder) -> String {
        switch a.tab {
        case .suggested:
            String(localized: "Select adds or removes.")
        case .steam:
            String(localized: "Select adds or removes. Games open through Steam; Mac TV returns when you quit.")
        case .macApp:
            String(localized: "Select adds or removes. Type to filter.")
        case .website:
            String(localized: "Type with the keyboard or the remote's typing box.")
        }
    }

    /// Select verb follows the focused control (add/remove, show/hide, or plain Select).
    private func adderHints(_ a: AppAdder) -> HintSet {
        .custom([.moveVertical("Choose"), .select(adderSelectVerb(a)), .back("Close")])
    }

    private func adderSelectVerb(_ a: AppAdder) -> LocalizedStringResource {
        switch a.tab {
        case .website:
            return a.row == 3 ? "Add" : "Select"
        case .suggested:
            guard a.row == 1 else { return "Select" }
            let rows = tv.adderSuggestionRows
            guard rows.indices.contains(a.selected) else { return "Select" }
            switch rows[a.selected] {
            case .header:
                return "Select"
            case .moreServices:
                return a.moreServicesExpanded ? "Hide" : "Show"
            case .item(let pick):
                return tv.isOnHomeScreen(pick.service) ? "Remove from Home Screen" : "Add to Home Screen"
            }
        case .steam:
            guard a.row == 1 else { return "Select" }
            let games = tv.adderSteamGames
            guard games.indices.contains(a.selected) else { return "Select" }
            return tv.isOnHomeScreen(games[a.selected]) ? "Remove from Home Screen" : "Add to Home Screen"
        case .macApp:
            guard a.row == 2 else { return "Select" }
            let matches = tv.adderMatches
            guard matches.indices.contains(a.selected) else { return "Select" }
            return tv.isOnHomeScreen(matches[a.selected]) ? "Remove from Home Screen" : "Add to Home Screen"
        }
    }

    private func tab(_ title: String, _ tab: AppAdder.Tab, _ a: AppAdder) -> some View {
        let on = a.tab == tab
        return Text(title)
            .font(.tv(.caption1, emphasized: true))
            .padding(.horizontal, 30)
            .frame(height: 54)
            .focusInk(on)
            .background {
                if on { Capsule().fill(.white).matchedGeometryEffect(id: "tab", in: tabs) }
            }
            .tvButton(focused: on) {
                tv.adder?.tab = tab
                tv.adder?.row = 1
                tv.adder?.moreServicesExpanded = false
                tv.adder?.selected = tab == .suggested ? tv.firstFocusableSuggestionRow() : 0
            }
    }

    fileprivate static let listRow: CGFloat = 60
    private static let listGap: CGFloat = 6
    fileprivate static var listStride: CGFloat { listRow + listGap }
    /// Rows that fit on a tab; the Mac app tab has a search field above its own.
    private static let visibleRows = 8
    private static let visibleRowsUnderField = 6
    private static let contentHeight = CGFloat(visibleRows) * listStride
    private static let iconSlot = CGSize(width: 44, height: 44)

    /// Dim label/badge for apps still addable; On TV stays full white. Icons always full opacity.
    private func labelOpacity(dimmed: Bool, onPlate: Bool) -> Double {
        dimmed && !onPlate ? 0.55 : 1
    }

    private func listRowStyle<Content: View>(
        onPlate: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 18)
            .frame(height: Self.listRow)
            .background {
                if !onPlate {
                    RoundedRectangle.tv(Radius.button)
                        .fill(.white.opacity(0.06))
                }
            }
    }

    /// Builds row trees once per discrete selection change; `AdderScrollingList` interpolates `selected` alone.
    private func scrollingList<Rows: View>(
        selected: Int,
        count: Int,
        window: Int,
        plateVisible: Bool,
        animateSelection: Bool,
        @ViewBuilder rows: @escaping (_ onPlate: Bool) -> Rows
    ) -> some View {
        let viewport = CGFloat(min(window, max(count, 1))) * Self.listStride - Self.listGap
        return AdderScrollingList(
            selected: CGFloat(selected),
            count: count,
            window: window,
            plateVisible: plateVisible,
            viewportHeight: viewport,
            whiteRows: rows(false),
            blackRows: rows(true)
        )
        .animation(animateSelection ? Motion.focus : nil, value: selected)
    }

    /// Included / Suggested for you / More services. Select toggles On TV or expands More.
    @ViewBuilder private func suggestedList(_ a: AppAdder) -> some View {
        // One catalogue pass per body (not per animation frame).
        let rows = tv.adderSuggestionRows
        if rows.isEmpty {
            Text("Nothing to suggest right now.")
                .font(.tv(.caption1)).opacity(0.6)
                .frame(maxWidth: .infinity, minHeight: Self.listRow, alignment: .leading)
        } else {
            scrollingList(
                selected: a.selected,
                count: rows.count,
                window: Self.visibleRows,
                plateVisible: a.row == 1,
                animateSelection: true
            ) { onPlate in
                VStack(alignment: .leading, spacing: Self.listGap) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        switch row {
                        case .header(let title):
                            Text(title)
                                .font(.tv(.caption2, emphasized: true))
                                .foregroundStyle(onPlate ? Color.clear : Color.white.opacity(0.45))
                                .padding(.horizontal, 8)
                                .frame(height: Self.listRow, alignment: .bottomLeading)
                        case .moreServices:
                            listRowStyle(onPlate: onPlate) {
                                suggestedMoreLabel(expanded: a.moreServicesExpanded, onPlate: onPlate)
                            }
                            .modifier(AdderRowTap(enabled: !onPlate) {
                                tv.adder?.row = 1
                                tv.adder?.selected = index
                                tv.addSelectedSuggestion()
                            })
                        case .item(let pick):
                            let service = pick.service
                            let onHome = tv.isOnHomeScreen(service)
                            let removed = tv.adderRemovedFlash(for: pick.id)
                            listRowStyle(onPlate: onPlate) {
                                suggestedItemLabel(
                                    service: service,
                                    onHome: onHome,
                                    removed: removed,
                                    onPlate: onPlate,
                                    dimmed: !onHome || removed
                                )
                            }
                            .modifier(AdderRowTap(enabled: !onPlate) {
                                tv.adder?.row = 1
                                tv.adder?.selected = index
                                tv.addSelectedSuggestion()
                            })
                        }
                    }
                }
            }
            .animation(nil, value: a.tab)
        }
    }

    private func suggestedMoreLabel(expanded: Bool, onPlate: Bool) -> some View {
        HStack(spacing: 18) {
            // Chevron is the control glyph — keep it on both layers (black on the plate).
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.symbol(.small))
                .foregroundStyle(onPlate ? Color.black : Color.white)
                .frame(width: Self.iconSlot.width, height: Self.iconSlot.height)
            Text("More services")
                .font(.tv(.body)).lineLimit(1)
                .foregroundStyle(onPlate ? Color.black : Color.white)
            Spacer()
            Text(expanded ? "Hide" : "Show")
                .font(.tv(.caption2, emphasized: true))
                .foregroundStyle(onPlate ? Color.black.opacity(0.55) : Color.white.opacity(0.55))
        }
    }

    private func suggestedItemLabel(service: Service, onHome: Bool, removed: Bool, onPlate: Bool, dimmed: Bool) -> some View {
        HStack(spacing: 18) {
            Group {
                if onPlate {
                    Color.clear
                } else {
                    suggestionIcon(service)
                }
            }
            .frame(width: Self.iconSlot.width, height: Self.iconSlot.height)
            Text(service.name).font(.tv(.body)).lineLimit(1)
                .foregroundStyle(onPlate ? Color.black : Color.white)
                .opacity(labelOpacity(dimmed: dimmed, onPlate: onPlate))
            Spacer()
            adderBadge(onHome: onHome, removed: removed, onPlate: onPlate)
                .opacity(labelOpacity(dimmed: dimmed, onPlate: onPlate))
        }
    }

    @ViewBuilder private func adderBadge(onHome: Bool, removed: Bool, onPlate: Bool) -> some View {
        let label = removed ? String(localized: "Removed") : onHome ? String(localized: "On TV") : nil
        if let label {
            Text(label)
                .font(.tv(.caption2, emphasized: true))
                .foregroundStyle(onPlate ? Color.black.opacity(0.55) : Color.white.opacity(0.55))
        }
    }

    private func suggestionIcon(_ service: Service) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let image = SuggestionIcons.image(for: service)
        return ZStack {
            shape.fill(Color(hex: service.accent))
            if let image {
                Image(nsImage: image).resizable().clipShape(shape)
            } else {
                Image(systemName: "play.tv.fill")
                    .font(.symbol(.small))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
            }
        }
        .frame(width: Self.iconSlot.width, height: Self.iconSlot.height)
        .id(service.id)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func steamList(_ a: AppAdder) -> some View {
        // Snapshot once per body — not again for the black text layer's icon path.
        let games = tv.adderSteamGames
        scrollingList(
            selected: a.selected,
            count: games.count,
            window: Self.visibleRows,
            plateVisible: a.row == 1 && !games.isEmpty,
            animateSelection: true
        ) { onPlate in
            VStack(alignment: .leading, spacing: Self.listGap) {
                ForEach(Array(games.enumerated()), id: \.element.appID) { index, game in
                    let added = tv.isOnHomeScreen(game)
                    let removed = tv.adderRemovedFlash(for: game.appID)
                    listRowStyle(onPlate: onPlate) {
                        steamLabel(game: game, added: added, removed: removed, onPlate: onPlate, dimmed: !added || removed)
                    }
                    .modifier(AdderRowTap(enabled: !onPlate) {
                        tv.adder?.row = 1
                        tv.adder?.selected = index
                        tv.addSelectedSteamGame()
                    })
                }
                if games.count == 1 {
                    Text("No Steam games installed yet. Install some in Steam and they'll show up here.")
                        .font(.tv(.caption2)).opacity(onPlate ? 0 : 0.6).padding(.top, 6)
                }
            }
        }
        .animation(nil, value: a.tab)
    }

    private func steamLabel(game: SteamLibrary.Game, added: Bool, removed: Bool, onPlate: Bool, dimmed: Bool) -> some View {
        HStack(spacing: 18) {
            Group {
                if onPlate {
                    Color.clear
                } else if game == SteamLibrary.bigPicture, let url = SteamLibrary.appURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                } else {
                    Image(systemName: "gamecontroller.fill").font(.symbol(.medium))
                }
            }
            .frame(width: Self.iconSlot.width, height: Self.iconSlot.height)
            Text(game.name).font(.tv(.body)).lineLimit(1)
                .foregroundStyle(onPlate ? Color.black : Color.white)
                .opacity(labelOpacity(dimmed: dimmed, onPlate: onPlate))
            Spacer()
            adderBadge(onHome: added, removed: removed, onPlate: onPlate)
                .opacity(labelOpacity(dimmed: dimmed, onPlate: onPlate))
        }
    }

    @ViewBuilder private func macList(_ a: AppAdder) -> some View {
        let matches = tv.adderMatches
        if matches.isEmpty {
            Text("No apps match.").font(.tv(.caption1)).opacity(0.6)
                .frame(maxWidth: .infinity, minHeight: Self.listRow, alignment: .leading)
        } else {
            scrollingList(
                selected: a.selected,
                count: matches.count,
                window: Self.visibleRowsUnderField,
                plateVisible: a.row == 2,
                animateSelection: true
            ) { onPlate in
                VStack(spacing: Self.listGap) {
                    ForEach(Array(matches.enumerated()), id: \.element.bundleID) { index, app in
                        let added = tv.isOnHomeScreen(app)
                        let removed = tv.adderRemovedFlash(for: app.bundleID)
                        listRowStyle(onPlate: onPlate) {
                            macLabel(app: app, added: added, removed: removed, onPlate: onPlate, dimmed: !added || removed)
                        }
                        .modifier(AdderRowTap(enabled: !onPlate) {
                            tv.adder?.row = 2
                            tv.adder?.selected = index
                            tv.addSelectedMacApp()
                        })
                    }
                }
            }
            .animation(nil, value: a.query)
            .animation(nil, value: a.tab)
        }
    }

    private func macLabel(app: InstalledApps.App, added: Bool, removed: Bool, onPlate: Bool, dimmed: Bool) -> some View {
        HStack(spacing: 18) {
            Group {
                if onPlate {
                    Color.clear
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
                }
            }
            .frame(width: Self.iconSlot.width, height: Self.iconSlot.height)
            Text(app.name).font(.tv(.body)).lineLimit(1)
                .foregroundStyle(onPlate ? Color.black : Color.white)
                .opacity(labelOpacity(dimmed: dimmed, onPlate: onPlate))
            Spacer()
            adderBadge(onHome: added, removed: removed, onPlate: onPlate)
                .opacity(labelOpacity(dimmed: dimmed, onPlate: onPlate))
        }
    }
}

/// Tap only on the visible (white) row layer — black mask layer skips gestures.
private struct AdderRowTap: ViewModifier {
    var enabled: Bool
    var action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.tvButton(action: action)
        } else {
            content.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Plate + mask share one `Animatable` selection. Row trees are not rebuilt per spring frame.
private struct AdderScrollingList<Rows: View>: View, Animatable {
    /// Unsafe: Animatable reads/writes this off the main actor during interpolation.
    nonisolated(unsafe) var selected: CGFloat
    var count: Int
    var window: Int
    var plateVisible: Bool
    var viewportHeight: CGFloat
    var whiteRows: Rows
    var blackRows: Rows

    nonisolated var animatableData: CGFloat {
        get { selected }
        set { selected = newValue }
    }

    var body: some View {
        let stride = AddAppSheet.listStride
        let start = min(max(0, selected - CGFloat(window) / 2), CGFloat(max(0, count - window)))
        let plateY = (selected - start) * stride
        let plate = RoundedRectangle.tv(Radius.button)

        ZStack(alignment: .topLeading) {
            plate
                .fill(.white)
                .frame(height: AddAppSheet.listRow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(y: plateY)
                .opacity(plateVisible ? 1 : 0)
                .allowsHitTesting(false)

            whiteRows
                .offset(y: -start * stride)

            blackRows
                .offset(y: -start * stride)
                .mask(alignment: .topLeading) {
                    plate
                        .frame(height: AddAppSheet.listRow)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .offset(y: plateY)
                }
                .opacity(plateVisible ? 1 : 0)
                .allowsHitTesting(false)
        }
        .frame(height: viewportHeight, alignment: .top)
        .clipped()
    }
}

/// A text field drawn for the TV: typed into by the D-pad flow, with a blinking caret when focused.
struct AdderField: View {
    let label: String
    let text: String
    let placeholder: String
    let focused: Bool
    let tap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.tv(.caption2, emphasized: true)).tracking(1).textCase(.uppercase).opacity(0.6)
            TypedText(text: text, placeholder: placeholder, focused: focused)
                .font(.tv(.callout))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .frame(height: 72)
                .background(focused ? .white : .white.opacity(0.08), in: RoundedRectangle.tv(Radius.row))
                .animation(Motion.focus, value: focused)
        }
        .reportsTypingFieldBottom(focused: focused)
        .tvButton(focused: focused, action: tap)
    }
}
