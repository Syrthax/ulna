import Foundation
import Testing
@testable import UlnaCore

@Suite("File operations")
struct FileOperationsTests {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-fileops-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @Test func guessesFileOrFolderFromName() {
        for file in ["main.c", "a/b/c.txt", ".gitignore", ".env.local", "Dockerfile", "Makefile", "LICENSE", "src/Dockerfile"] {
            #expect(FileOperations.looksLikeFile(file), "\(file) should be a file")
        }
        for folder in ["src", "docs/", "my-folder", "node_modules", "v1.", "", "."] {
            #expect(!FileOperations.looksLikeFile(folder), "\(folder) should be a folder")
        }
    }

    @Test func createsFileAndNestedPath() throws {
        let file = try FileOperations.createFile(named: "main.c", in: root)
        #expect(FileManager.default.fileExists(atPath: file.path))
        let nested = try FileOperations.createFile(named: "src/util/math.c", in: root)
        #expect(nested.path.hasSuffix("src/util/math.c"))
        #expect(FileManager.default.fileExists(atPath: nested.path))
    }

    @Test func movesAndCopiesIntoFolders() throws {
        let fm = FileManager.default
        let a = try FileOperations.createFile(named: "a.txt", in: root)
        let sub = try FileOperations.createFolder(named: "sub", in: root)
        let inner = try FileOperations.createFolder(named: "inner", in: sub)
        // Move.
        let moved = try #require(try FileOperations.transfer(a, into: sub))
        #expect(moved.lastPathComponent == "a.txt" && fm.fileExists(atPath: moved.path) && !fm.fileExists(atPath: a.path))
        // Dropping onto its own parent does nothing.
        #expect(try FileOperations.transfer(moved, into: sub) == nil)
        // Copy keeps the original.
        let copied = try #require(try FileOperations.transfer(moved, into: root, copy: true))
        #expect(fm.fileExists(atPath: copied.path) && fm.fileExists(atPath: moved.path))
        // Never overwrite.
        #expect(throws: FileOperationError.self) { try FileOperations.transfer(copied, into: sub) }
        // A folder can't go inside itself or its descendants.
        #expect(throws: FileOperationError.self) { try FileOperations.transfer(sub, into: inner) }
        #expect(throws: FileOperationError.self) { try FileOperations.transfer(sub, into: sub, copy: true) }
    }

    @Test func createsFolder() throws {
        let folder = try FileOperations.createFolder(named: "a/b", in: root)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    @Test func rejectsBadNames() throws {
        _ = try FileOperations.createFile(named: "taken.txt", in: root)
        #expect(throws: FileOperationError.emptyName) { try FileOperations.createFile(named: "   ", in: root) }
        #expect(throws: FileOperationError.alreadyExists("taken.txt")) { try FileOperations.createFile(named: "taken.txt", in: root) }
        for bad in ["..", "a//b", "/abs", "x/../y", "trailing/"] {
            #expect(throws: FileOperationError.invalidName(bad)) { try FileOperations.createFile(named: bad, in: root) }
        }
    }

    @Test func renamesIncludingCaseOnly() throws {
        let file = try FileOperations.createFile(named: "readme.md", in: root)
        let upper = try FileOperations.rename(file, to: "README.md")
        let listing = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(listing.contains("README.md"))
        #expect(!listing.contains("readme.md"))
        let other = try FileOperations.createFile(named: "other.md", in: root)
        #expect(throws: FileOperationError.alreadyExists("README.md")) { try FileOperations.rename(other, to: "README.md") }
        #expect(throws: FileOperationError.invalidName("x/y")) { try FileOperations.rename(upper, to: "x/y") }
    }

    @Test func trashesAndReportsMissing() throws {
        let file = try FileOperations.createFile(named: "gone.txt", in: root)
        try FileOperations.trash(file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(throws: FileOperationError.missing("gone.txt")) { try FileOperations.trash(file) }
    }

    @Test func rebaseAndDescendant() {
        let base = URL(fileURLWithPath: "/w/src")
        #expect(FileOperations.isSameOrDescendant(URL(fileURLWithPath: "/w/src/a.c"), of: base))
        #expect(!FileOperations.isSameOrDescendant(URL(fileURLWithPath: "/w/srcx/a.c"), of: base))
        #expect(FileOperations.rebase(URL(fileURLWithPath: "/w/src/a/b.c"), from: base, to: URL(fileURLWithPath: "/w/lib")).path == "/w/lib/a/b.c")
    }
}
