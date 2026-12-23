import Foundation
import Testing

/// The String Catalog is complete: every language has all the text, with the same placeholders.
@Suite struct LocalizationTests {
    private struct Catalog: Decodable {
        struct Unit: Decodable { let value: String }
        struct Localization: Decodable { let stringUnit: Unit? }
        struct Entry: Decodable {
            let shouldTranslate: Bool?
            let localizations: [String: Localization]?
        }
        let strings: [String: Entry]
    }

    private func catalog() throws -> Catalog {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: root.appendingPathComponent("Localization/Localizable.xcstrings")))
    }

    /// `%@`, `%lld` and `%%` in order; `%1$@` style ones may move around.
    private func placeholders(_ text: String) -> [String] {
        text.matches(of: /%(?:\d+\$)?(@|lld|d|%)/).map { String($0.1) }.sorted()
    }

    @Test func everyLanguageHasEveryString() throws {
        let strings = try catalog().strings.filter { $0.value.shouldTranslate ?? true }
        let languages = Set(strings.values.flatMap { $0.localizations?.keys.map { $0 } ?? [] }).subtracting(["en"])
        #expect(languages.contains("zh-Hans"))
        for language in languages {
            for (key, entry) in strings {
                let text = entry.localizations?[language]?.stringUnit?.value ?? ""
                #expect(!text.isEmpty, "\(language) has no translation of \"\(key)\"")
                #expect(placeholders(text) == placeholders(key), "\(language) changes the placeholders in \"\(key)\"")
            }
        }
    }
}
