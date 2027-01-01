import Foundation

/// The options Mac TV was started with.
struct LaunchArguments {
    static let current = LaunchArguments(CommandLine.arguments)

    private let arguments: [String]

    init(_ arguments: [String]) { self.arguments = arguments }

    func contains(_ option: String) -> Bool { arguments.contains(option) }

    /// What follows an option, up to the next one.
    func values(after option: String) -> [String] {
        guard let index = arguments.firstIndex(of: option) else { return [] }
        return arguments[(index + 1)...].prefix { !$0.hasPrefix("-") }.map { $0 }
    }

    func value(after option: String) -> String? { values(after: option).first }
}
