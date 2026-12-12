import Foundation
import Testing
@testable import UlnaCore

@Suite struct LineDiffTests {
    @Test func equalTextHasNoRegions() {
        #expect(LineDiff.regions(old: "a\nb\n", new: "a\nb\n").isEmpty)
    }

    @Test func addedModifiedDeleted() {
        let old = "one\ntwo\nthree\nfour\nfive\n"
        let new = "one\nTWO\nthree\nfive\nsix\n"
        let regions = LineDiff.regions(old: old, new: new)
        #expect(regions.map(\.kind) == [.modified, .deleted, .added])
        #expect(regions[0].lines == 1..<2)
        #expect(regions[0].oldLines == ["two"])
        #expect(regions[1].lines == 3..<3)
        #expect(regions[1].oldLines == ["four"])
        #expect(regions[2].lines == 4..<5)
    }

    @Test func newFileIsAllAdded() {
        let regions = LineDiff.regions(old: "", new: "a\nb\n")
        #expect(regions.count == 1)
        #expect(regions[0].kind == .added)
        #expect(regions[0].lines == 0..<2)
    }

    @Test func trailingNewlineDoesNotCreatePhantomLine() {
        #expect(LineDiff.split("a\nb\n") == ["a", "b"])
        #expect(LineDiff.split("a\r\nb") == ["a", "b"])
        #expect(LineDiff.split("") == [])
    }
}

@Suite struct UnifiedDiffTests {
    let sample = """
    diff --git a/f.txt b/f.txt
    index 111..222 100644
    --- a/f.txt
    +++ b/f.txt
    @@ -1,3 +1,3 @@ title
     keep
    -old
    +new
     tail
    @@ -10,2 +10,3 @@
     x
    +added
     y

    """

    @Test func parsesHunksAndNumbers() {
        let diff = UnifiedDiffParser.parse(sample)
        #expect(diff.hunks.count == 2)
        #expect(diff.header.hasPrefix("diff --git"))
        let first = diff.hunks[0]
        #expect(first.oldStart == 1 && first.newCount == 3)
        #expect(first.lines.map(\.kind) == [.context, .removed, .added, .context])
        #expect(first.lines[1].oldNumber == 2 && first.lines[2].newNumber == 2)
        #expect(first.addedCount == 1 && first.removedCount == 1)
        #expect(diff.hunks[1].lines[1].newNumber == 11)
    }

    @Test func patchForHunkIsApplicable() {
        let diff = UnifiedDiffParser.parse(sample)
        let patch = diff.patch(for: diff.hunks[1])
        #expect(patch.contains("+++ b/f.txt\n@@ -10,2 +10,3 @@"))
        #expect(!patch.contains("-old"))
    }

    @Test func binaryAndEmpty() {
        #expect(UnifiedDiffParser.parse("diff --git a/x b/x\nBinary files a/x and b/x differ\n").isBinary)
        #expect(UnifiedDiffParser.parse("").isEmpty)
    }

    @Test func untrackedFileDiff() {
        let diff = FileDiff.allAdded("a\nb\n", path: "n.txt")
        #expect(diff.hunks[0].addedCount == 2)
        #expect(diff.hunks[0].header == "@@ -0,0 +1,2 @@")
    }
}

@Suite struct ConflictParserTests {
    let text = "top\n<<<<<<< HEAD\nmine\n=======\ntheirs\n>>>>>>> feature\nbottom\n"

    @Test func findsBlock() {
        let blocks = ConflictParser.blocks(in: text)
        #expect(blocks.count == 1)
        #expect(blocks[0].start == 1 && blocks[0].separator == 3 && blocks[0].end == 5)
        #expect(blocks[0].currentLabel == "HEAD" && blocks[0].incomingLabel == "feature")
    }

    @Test func resolutions() {
        let block = ConflictParser.blocks(in: text)[0]
        #expect(ConflictParser.resolve(block, as: .current, in: text) == "top\nmine\nbottom\n")
        #expect(ConflictParser.resolve(block, as: .incoming, in: text) == "top\ntheirs\nbottom\n")
        #expect(ConflictParser.resolve(block, as: .both, in: text) == "top\nmine\ntheirs\nbottom\n")
    }

    @Test func diff3Base() {
        let t = "<<<<<<< a\nx\n||||||| base\nb\n=======\ny\n>>>>>>> c\n"
        let block = ConflictParser.blocks(in: t)[0]
        #expect(block.baseLines == 3..<4)
        #expect(ConflictParser.resolve(block, as: .current, in: t) == "x\n")
        #expect(ConflictParser.resolve(block, as: .base, in: t) == "b\n")
    }

    @Test func strayMarkerIgnoredAndTwoBlocks() {
        #expect(ConflictParser.blocks(in: "<<<<<<< lonely\nfoo\n").isEmpty)
        let two = text + text
        #expect(ConflictParser.blocks(in: two).count == 2)
    }

    @Test func preservesCRLF() {
        let t = "<<<<<<< a\r\nx\r\n=======\r\ny\r\n>>>>>>> b\r\n"
        let block = ConflictParser.blocks(in: t)[0]
        #expect(ConflictParser.resolve(block, as: .incoming, in: t) == "y\r\n")
    }
}

@Suite struct SessionStoreTests {
    @Test func roundTripWithUnsavedBuffer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-session-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        let folder = URL(fileURLWithPath: "/tmp/project")
        let snapshot = SessionSnapshot(
            folder: folder.path,
            tabs: [SessionTab(path: "/tmp/project/a.swift", cursor: 5, scrollY: 40), SessionTab(path: "/tmp/project/b.swift")],
            activePath: "/tmp/project/a.swift", sidebarMode: "git"
        )
        store.save(snapshot, folder: folder, buffers: ["/tmp/project/a.swift": "unsaved text"])
        let loaded = try #require(store.load(folder: folder))
        #expect(loaded.tabs.count == 2 && loaded.activePath == "/tmp/project/a.swift")
        #expect(loaded.tabs[0].cursor == 5)
        #expect(store.unsavedText(loaded.tabs[0], folder: folder) == "unsaved text")
        #expect(loaded.tabs[1].unsavedFile == nil)

        // A later save without the buffer removes it.
        store.save(snapshot, folder: folder, buffers: [:])
        let again = try #require(store.load(folder: folder))
        #expect(store.unsavedText(again.tabs[0], folder: folder) == nil)
        store.clear(folder: folder)
        #expect(store.load(folder: folder) == nil)
    }

    @Test func missingSessionIsNil() {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(store.load(folder: URL(fileURLWithPath: "/nowhere")) == nil)
    }
}
