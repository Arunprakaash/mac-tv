import SwiftUI

struct PairSheet: View {
    let tv: TVController

    var body: some View {
        let links = tv.pairingGuest ? tv.remoteGuestLinks : tv.remoteLinks
        HStack(alignment: .center, spacing: 52) {
            // Top-aligned, so the codes stay level when one has an address to type under it.
            HStack(alignment: .top, spacing: 24) {
                if links.isEmpty {
                    RoundedRectangle.tv(Radius.card).fill(.white.opacity(0.1))
                        .frame(width: 300, height: 300)
                        .overlay(Text("Connect to Wi-Fi\nor Tailscale").multilineTextAlignment(.center)
                            .font(.tv(.caption2)).opacity(0.7))
                }
                ForEach(links) { link in
                    VStack(spacing: 14) {
                        if let qr = link.qr {
                            Image(nsImage: qr).interpolation(.none).resizable()
                                .frame(width: 260, height: 260)
                                .padding(20)
                                .background(.white, in: RoundedRectangle.tv(Radius.card))
                        }
                        Text(link.label).font(.tv(.caption2)).opacity(0.8)
                        if let fallback = link.fallback {
                            Text("or open \(fallback)").font(.tv(.caption2)).monospacedDigit().opacity(0.5)
                        }
                    }
                }
            }
            .id(tv.pairingGuest)
            .transition(Motion.swap)
            VStack(alignment: .leading, spacing: 18) {
                Text("Use your phone as a remote").font(.tv(.title3, emphasized: true))
                Text("Scan with your phone's camera. Code \(tv.pairingGuest ? tv.remoteGuestToken : tv.remoteToken)")
                    .font(.tv(.caption2)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                VStack(spacing: 10) {
                    pairRow(String(localized: "Phone access"), value: tv.pairingGuest ? String(localized: "Guest, 24 hours") : String(localized: "Full"),
                            focused: tv.pairingFocusedRow == .access) { tv.pairingGuest.toggle() }
                    if tv.pairingRows.contains(.display) {
                        let displays = tv.availableTVDisplays
                        pairRow(String(localized: "Display"), value: (displays.first(where: \.current) ?? displays.first)?.name,
                                focused: tv.pairingFocusedRow == .display) { tv.stepPairingDisplay() }
                    }
                    pairRow(String(localized: "Show this at launch"), value: tv.preferences.showPairingAtLaunch ? String(localized: "On") : String(localized: "Off"),
                            focused: tv.pairingFocusedRow == .showAtLaunch) {
                        tv.preferences.showPairingAtLaunch.toggle()
                    }
                }
                .padding(.top, 8)
                InputHintsBar(tv: tv, set: pairHints)
                    .padding(.top, 10)
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
        .animation(Motion.appear, value: tv.pairingGuest)
        .tvSheet()
    }

    private var pairHints: HintSet {
        switch tv.pairingFocusedRow {
        case .access, .showAtLaunch:
            // ←→ and OK both flip — Toggle only.
            .custom([.moveVertical("Choose"), .select("Toggle"), .back("Close")])
        case .display:
            .custom([.moveVertical("Choose"), .moveHorizontal("Change"), .back("Close")])
        }
    }

    private func pairRow(_ title: String, value: String? = nil, focused: Bool,
                         action: @escaping () -> Void) -> some View {
        HStack(spacing: 16) {
            Text(title).lineLimit(1)
            Spacer(minLength: 16)
            if let value { Text(value).opacity(0.6) }
        }
        .font(.tv(.callout))
        .focusRow(focused: focused)
        .tvButton(focused: focused, action: action)
    }
}
