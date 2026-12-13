import Foundation
import Testing
@testable import MacTV

/// Add App finds apps one folder down (Chrome Apps, Shortcuts folders) and ones made after launch.
@Suite struct InstalledAppsTests {
    private func makeApp(_ name: String, id: String, in folder: URL) throws {
        let contents = folder.appendingPathComponent("\(name).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    @Test func findsAppsInTheFolderAndOneFolderDown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try makeApp("Top", id: "test.top", in: root)
        try makeApp("Shortcut", id: "test.shortcut", in: root.appendingPathComponent("Shortcuts"))
        try makeApp("Too Deep", id: "test.deep", in: root.appendingPathComponent("a/b"))
        // A folder that isn't an app bundle, with no bundle identifier, is skipped.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Broken.app"), withIntermediateDirectories: true)

        let found = InstalledApps.scan([root.path])
        #expect(found.map(\.bundleID) == ["test.shortcut", "test.top"])
        #expect(found.first?.name == "Shortcut")

        // One made later appears on the next scan.
        try makeApp("Later", id: "test.later", in: root)
        #expect(InstalledApps.scan([root.path]).map(\.bundleID).contains("test.later"))
    }
}
