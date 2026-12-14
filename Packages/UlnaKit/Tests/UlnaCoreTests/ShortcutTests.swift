import Foundation
import Testing
@testable import UlnaCore

@Suite struct ShortcutTests {
    @Test func defaultsAreUniqueAndAssignable() {
        var seen: [KeyShortcut: ShortcutAction] = [:]
        for action in ShortcutAction.allCases {
            guard let shortcut = action.defaultShortcut else { continue }
            #expect(seen[shortcut] == nil, "\(action) duplicates \(String(describing: seen[shortcut]))")
            seen[shortcut] = action
            #expect(ShortcutRules.invalidReason(shortcut) == nil, "\(action)")
            #expect(ShortcutRules.reservedOwner(shortcut) == nil, "\(action)")
        }
    }

    @Test func serializationRoundTrips() {
        for action in ShortcutAction.allCases {
            guard let shortcut = action.defaultShortcut else { continue }
            #expect(KeyShortcut(serialized: shortcut.serialized) == shortcut, "\(action)")
        }
        #expect(KeyShortcut("+", .command).serialized == "cmd+plus")
        #expect(KeyShortcut(serialized: "cmd+plus") == KeyShortcut("+", .command))
        #expect(KeyShortcut(serialized: "bogus+x") == nil)
    }

    @Test func rejectsDuplicatesAndReserved() {
        var map = ShortcutMap()
        // ⌘G belongs to Find Next.
        #expect(map.set(KeyShortcut("g", .command), for: .save) == .taken(by: .findNext))
        #expect(map.shortcut(for: .save) == ShortcutAction.save.defaultShortcut)
        // ⌘Q is the system's.
        #expect(map.set(KeyShortcut("q", .command), for: .save) == .reserved("Quit"))
        // Bare letters would break typing.
        if case .invalid = map.set(KeyShortcut("a"), for: .save) {} else { Issue.record("expected invalid") }
        // Function keys alone are fine.
        #expect(map.set(KeyShortcut("f5"), for: .save) == nil)
    }

    @Test func overridesFreeTheOldShortcutAndPersist() {
        var map = ShortcutMap()
        #expect(map.set(KeyShortcut("y", .command), for: .save) == nil)
        #expect(map.shortcut(for: .save) == KeyShortcut("y", .command))
        // ⌘S is now free for another action.
        #expect(map.set(KeyShortcut("s", .command), for: .saveAll) == nil)
        let restored = ShortcutMap(json: map.json)
        #expect(restored == map)
        #expect(restored.shortcut(for: .saveAll) == KeyShortcut("s", .command))
        map.set(nil, for: .save)
        #expect(map.shortcut(for: .save) == nil)
        map.reset(.save)
        #expect(map.shortcut(for: .save) == ShortcutAction.save.defaultShortcut)
    }
}
