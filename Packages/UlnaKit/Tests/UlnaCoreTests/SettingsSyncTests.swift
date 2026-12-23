import Foundation
import Testing
@testable import UlnaCore

@Suite struct SettingsSyncTests {
    @Test func roundTripsAndKeepsBooleansApart() throws {
        let snapshot = SettingsSnapshot(
            device: "A", deviceName: "Studio", updated: Date(timeIntervalSince1970: 1000),
            values: ["editor.fontSize": .number(14), "editor.minimap": .bool(true), "workbench.colorThemeID": .string("x/y")],
            extensions: ["esbenp.prettier-vscode"]
        )
        let data = try #require(SettingsSync.encode(snapshot))
        #expect(SettingsSync.decode(data) == snapshot)
        #expect(SettingValue(NSNumber(value: true)) == .bool(true))
        #expect(SettingValue(NSNumber(value: 1)) == .number(1))
        #expect(SettingValue([1, 2]) == nil)
    }

    @Test func changesOnlyAllowedDifferentValues() {
        let remote = SettingsSnapshot(device: "B", deviceName: "Air", updated: Date(),
                                      values: ["a": .bool(true), "b": .number(2), "secret": .string("x")], extensions: ["Pub.One", "pub.two"])
        let changes = SettingsSync.changes(from: remote, local: ["a": .bool(true), "b": .number(1)], allowed: ["a", "b"])
        #expect(changes == ["b": .number(2)])
        #expect(SettingsSync.missingExtensions(remote: remote, installed: ["pub.one"]) == ["pub.two"])
    }

    @Test func rejectsNewerFormatsAndGarbage() {
        #expect(SettingsSync.decode(Data(#"{"version": 99, "device": "A", "updated": 1, "values": {}}"#.utf8)) == nil)
        #expect(SettingsSync.decode(Data("not json".utf8)) == nil)
    }
}
