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

    /// An app saved from a script has no bundle identifier (issue #44): it's kept by where it is.
    @Test func findsScriptAppsWithoutABundleIdentifier() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Movie Night.app/Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "applet", "CFBundleName": "Movie Night"], format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let binary = contents.appendingPathComponent("MacOS/applet")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)

        let app = try #require(InstalledApps.scan([root.path]).first)
        #expect(app.name == "Movie Night")
        #expect(app.bundleID == "path:" + app.path)
        #expect(InstalledApps.url(for: app.bundleID)?.path == app.path)
        // Gone from the disk, gone from the home screen.
        try FileManager.default.removeItem(at: root)
        #expect(InstalledApps.url(for: app.bundleID) == nil)
    }
}
