import Foundation
import Testing
@testable import UlnaCore

struct LocalHistoryTests {
    private func makeHistory() -> LocalHistory {
        LocalHistory(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ulna-history-\(UUID().uuidString)"))
    }

    @Test func recordsNewestFirstAndSkipsDuplicates() {
        let history = makeHistory()
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let file = URL(fileURLWithPath: "/p/main.c")
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(history.record("one", for: file, date: start))
        #expect(!history.record("one", for: file, date: start.addingTimeInterval(5)))
        #expect(history.record("two", for: file, date: start.addingTimeInterval(10)))
        let versions = history.versions(for: file)
        #expect(versions.count == 2)
        #expect(history.text(of: versions[0]) == "two")
        #expect(history.text(of: versions[1]) == "one")
    }

    @Test func sameMillisecondStillOrders() {
        let history = makeHistory()
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let file = URL(fileURLWithPath: "/p/a.txt")
        let now = Date()
        history.record("a", for: file, date: now)
        history.record("b", for: file, date: now)
        #expect(history.versions(for: file).map { history.text(of: $0) } == ["b", "a"])
    }

    @Test func keepsOnlyTheLimit() {
        var history = makeHistory()
        history.limit = 3
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let file = URL(fileURLWithPath: "/p/a.txt")
        for index in 0..<6 { history.record("v\(index)", for: file, date: Date(timeIntervalSince1970: TimeInterval(1000 + index))) }
        #expect(history.versions(for: file).map { history.text(of: $0) } == ["v5", "v4", "v3"])
    }

    @Test func filesAreKeptApartAndBigFilesSkipped() {
        let history = makeHistory()
        defer { try? FileManager.default.removeItem(at: history.directory) }
        history.record("x", for: URL(fileURLWithPath: "/p/a.txt"))
        #expect(history.versions(for: URL(fileURLWithPath: "/p/b.txt")).isEmpty)
        #expect(!history.record(String(repeating: "x", count: LocalHistory.maxFileSize + 1), for: URL(fileURLWithPath: "/p/c.txt")))
    }
}
