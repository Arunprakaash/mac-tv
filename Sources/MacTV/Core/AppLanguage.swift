import Foundation

/// The language Mac TV is showing: the first of the Mac's languages it's translated into, else English.
///
/// Text in the code is English, and is also the key into `Localization/Localizable.xcstrings`. SwiftUI's
/// `Text("…")` looks itself up; a plain `String` needs `String(localized: "…")`. Run
/// `scripts/update-strings.sh` after adding or changing any.
enum AppLanguage {
    static let identifier = Bundle.main.preferredLocalizations.first ?? "en"
    static let isEnglish = identifier.hasPrefix("en")
    static let locale = Locale(identifier: identifier)
}
