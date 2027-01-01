import Foundation

/// A folder of a test's own, in the ignored `work/tests`. `name` helps tell whose it was if a crash leaves it behind.
enum TestFolder {
    static let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func path(_ name: String = "test") -> URL {
        project.appendingPathComponent("work/tests/\(name)-\(UUID().uuidString)", isDirectory: true)
    }
}

/// Runs a test with a folder that's there before it starts and gone when it ends.
func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = TestFolder.path()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}
