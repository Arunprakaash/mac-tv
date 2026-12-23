import Foundation

/// The phone remote. Any phone browser opens it; "Add to Home Screen" makes it feel like an app.
///
/// Its markup, styles and script live in `Page/` as ordinary web files. They're served as one
/// page, with the stylesheet and script put inline, so the phone loads the remote in one request.
enum RemotePage {
    static let html: String = load(strings: translations(for: AppLanguage.identifier), language: AppLanguage.identifier)

    /// The page's text in the Mac's language (`Localization/Remote.xcstrings`), so the phone matches the TV and
    /// the messages the Mac sends it. Empty for English, which the page is written in.
    static func translations(for language: String, in bundle: Bundle = .main) -> [String: String] {
        guard !language.hasPrefix("en"),
              let file = bundle.url(forResource: "Remote", withExtension: "strings", subdirectory: nil, localization: language),
              let strings = NSDictionary(contentsOf: file) as? [String: String] else { return [:] }
        return strings
    }

    /// The page's files were found, so phones get the real remote.
    static var available: Bool { pageFolder != nil }

    static func load(strings: [String: String] = [:], language: String = "en") -> String {
        guard let folder = pageFolder,
              let page = try? String(contentsOf: folder.appendingPathComponent("remote.html"), encoding: .utf8),
              let style = try? String(contentsOf: folder.appendingPathComponent("remote.css"), encoding: .utf8),
              let script = try? String(contentsOf: folder.appendingPathComponent("remote.js"), encoding: .utf8)
        else {
            Log.remote.fault("The phone remote's page is missing from the app")
            return "<!doctype html><meta charset=\"utf-8\"><title>Mac TV Remote</title>"
                + "<p>The remote page is missing. Reinstall Mac TV.</p>"
        }
        return page
            .replacingOccurrences(of: #"<link rel="stylesheet" href="remote.css">"#, with: "<style>\n" + style + "</style>")
            .replacingOccurrences(of: #"<script src="remote.js"></script>"#,
                                  with: stringsScript(strings) + "<script>\n" + script + "</script>")
            .replacingOccurrences(of: #"<html lang="en">"#, with: strings.isEmpty ? #"<html lang="en">"# : "<html lang=\"\(language)\">")
    }

    /// JSON is a JavaScript value, apart from `</script>` ending the script early.
    private static func stringsScript(_ strings: [String: String]) -> String {
        guard !strings.isEmpty, let data = try? JSONEncoder().encode(strings) else { return "" }
        let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        return "<script>window.macTVStrings = \(json);</script>\n"
    }

    /// The package's resource bundle holds `Page/`. It's in the app's Resources folder, or next to
    /// the binary in a Swift build or test run.
    private static var pageFolder: URL? {
        let places = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent(),
                      Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()]
        for place in places.compactMap({ $0 }) {
            if let bundle = Bundle(url: place.appendingPathComponent("MacTV_MacTV.bundle")),
               let folder = bundle.url(forResource: "Page", withExtension: nil) {
                return folder
            }
        }
        return nil
    }

    private final class BundleMarker {}
}
