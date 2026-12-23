import Foundation
import Testing
import UlnaCore
@testable import UlnaLSP

@Suite struct ServerRegistryTests {
    /// TypeScript 7 has no tsserver.js: an install without it is incomplete and gets installed again (as TypeScript 5).
    @Test func typescriptInstallWithoutTsserverIsIncomplete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-servers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let modules = root.appendingPathComponent("typescript/node_modules")
        try FileManager.default.createDirectory(at: modules.appendingPathComponent(".bin"), withIntermediateDirectories: true)
        try "#!/usr/bin/env node".write(to: modules.appendingPathComponent(".bin/typescript-language-server"), atomically: true, encoding: .utf8)
        let previous = ServerRegistry.managed
        defer { ServerRegistry.managed = previous }
        ServerRegistry.managed = ManagedServers(root: root, node: URL(fileURLWithPath: "/usr/bin/true"))

        #expect(ServerRegistry.config(for: LanguageID(rawValue: "typescript"), path: "") == nil)
        #expect(ServerRegistry.installRecipe(for: LanguageID(rawValue: "typescript"))?.packages.contains("typescript@5") == true)

        try FileManager.default.createDirectory(at: modules.appendingPathComponent("typescript/lib"), withIntermediateDirectories: true)
        try "".write(to: modules.appendingPathComponent("typescript/lib/tsserver.js"), atomically: true, encoding: .utf8)
        #expect(ServerRegistry.config(for: LanguageID(rawValue: "typescript"), path: "")?.name == "TypeScript")
    }
}

@Suite struct RustupStubTests {
    @Test func stubWithoutComponentIsMissing() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-rustup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent(".cargo/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let toolchainBin = home.appendingPathComponent(".rustup/toolchains/stable-aarch64-apple-darwin/bin")
        try FileManager.default.createDirectory(at: toolchainBin, withIntermediateDirectories: true)
        let stub = bin.appendingPathComponent("rust-analyzer")
        #expect(!ServerRegistry.rustupHas("rust-analyzer", stub: stub))
        let real = toolchainBin.appendingPathComponent("rust-analyzer")
        try "#!/bin/sh\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: real.path)
        #expect(ServerRegistry.rustupHas("rust-analyzer", stub: stub))
    }
}
