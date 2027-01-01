import AppKit
import SwiftUI
import WebKit

struct PlayerFailure: Equatable {
    let message: String
    var selected = 0
}

@MainActor
@Observable
final class PlaybackDiagnostics: NSObject, WKNavigationDelegate {
    var result = String(localized: "Checking WebKit capabilities…")
    @ObservationIgnored private var web: WKWebView?
    let displays: String = NSScreen.screens.map { screen in
        let mode = CGDisplayCopyDisplayMode(screen.displayID)
        return "\(screen.localizedName): \(mode?.pixelWidth ?? 0) × \(mode?.pixelHeight ?? 0), \(Int(mode?.refreshRate ?? 0)) Hz"
    }.joined(separator: "\n")

    func start() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        web = view
        view.navigationDelegate = self
        view.customUserAgent = UserAgent.safari
        view.loadHTMLString("<!doctype html><title>Playback check</title>", baseURL: URL(string: "https://example.com/"))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            do {
                let value = try await webView.callAsyncJavaScript(DRMSelfTest.script, contentWorld: .page)
                self?.result = value as? String ?? String(localized: "No capability report available.")
            } catch { self?.result = String(localized: "Capability check failed: \(error.localizedDescription)") }
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        result = String(localized: "Capability check could not start: \(error.localizedDescription)")
    }
}

extension TVController {
    func openPlaybackCheck() {
        let check = PlaybackDiagnostics()
        playbackCheck = check
        check.start()
    }
    func recordPlayerFailure(_ web: WKWebView, error: Error? = nil) {
        guard web === webView, case .player = mode else { return }
        if let error, (error as NSError).code == NSURLErrorCancelled { return }
        if let error { Log.playback.failure("Streaming page didn't load", error) }
        else { Log.playback.error("Streaming page stopped responding") }
        playerFailure = PlayerFailure(message: error == nil
            ? String(localized: "The streaming page stopped responding.")
            : String(localized: "The streaming page couldn't load. Check the connection, then try again."))
    }
    func handlePlayerFailure(_ command: RemoteCommand) {
        guard var panel = playerFailure else { return }
        switch command {
        case .move(.left), .move(.up): panel.selected = max(0, panel.selected - 1)
        case .move(.right), .move(.down): panel.selected = min(2, panel.selected + 1)
        case .select: performPlayerRecovery(panel.selected); return
        case .back: goHome(); return
        default: return
        }
        playerFailure = panel
    }
    func performPlayerRecovery(_ action: Int) {
        switch action {
        case 0:
            playerFailure = nil
            playbackCoordinator.beginWebStart()
            webView?.reload()
        case 1:
            guard case .player(let service) = mode else { return }
            let url: URL?
            if let current = webView?.url, ["http", "https"].contains(current.scheme ?? "") { url = current }
            else if case .web(let original) = service.kind { url = original }
            else { url = nil }
            guard let url, let safari = KnownApp.safari.url else {
                showToast(String(localized: "Safari isn't available. Retry or return Home.")); return
            }
            NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
            goHome()
        default: goHome()
        }
    }
}

struct PlaybackFailureView: View {
    let tv: TVController
    var body: some View {
        VStack(spacing: 28) {
            Text("Playback needs attention").font(.tv(.title3, emphasized: true))
            Text(tv.playerFailure?.message ?? "").font(.tv(.body)).multilineTextAlignment(.center)
            HStack(spacing: 24) {
                ForEach(Array([String(localized: "Retry"), String(localized: "Open in Safari"), String(localized: "Home")].enumerated()), id: \.offset) { index, label in
                    ShelfButton(title: label, focused: tv.playerFailure?.selected == index, glass: false) {
                        tv.performPlayerRecovery(index)
                    }
                }
            }
            InputHintsBar(tv: tv, set: .chooser)
        }
        .tvSheet(width: 1280, alignment: .center)
        .background(.black.opacity(0.8))
    }
}

struct PlaybackCheckSheet: View {
    let tv: TVController
    var body: some View {
        if let check = tv.playbackCheck {
            PlaybackCheckContent(tv: tv, check: check)
        }
    }
}

private struct PlaybackCheckContent: View {
    let tv: TVController
    let check: PlaybackDiagnostics
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Playback check").font(.tv(.title3, emphasized: true))
            Text("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)").font(.tv(.caption1))
            Text(check.displays).font(.tv(.caption1))
            Text(check.result).font(.tv(.caption2).monospaced()).textSelection(.enabled)
            Text("These checks detect capabilities. Actual resolution, HDR and HDCP are not verified.")
                .font(.tv(.caption1, emphasized: true))
            Text("Netflix: check your plan, Safari compatibility and the display/cable requirements. Other services may limit embedded players. If a title fails, try Safari. Sign-in and subscription checks remain with each service.")
                .font(.tv(.caption1)).foregroundStyle(.white.opacity(0.75))
            InputHintsBar(tv: tv, set: .info)
        }
        .tvSheet(width: 1380)
    }
}
