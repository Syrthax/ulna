import Foundation
import Testing
@testable import UlnaCore

@Suite struct MarketplaceTests {
    @Test func decodesSearch() {
        let json = """
        {"offset":0,"totalSize":2,"extensions":[
        {"url":"u","files":{"download":"https://open-vsx.org/a.vsix","icon":"https://open-vsx.org/i.png"},"name":"python","namespace":"ms-python","version":"1.0.0","displayName":"Python","description":"d","downloadCount":5,"averageRating":4.5},
        {"files":{},"name":"x","namespace":"y","version":"2"}]}
        """
        let result = OpenVSXClient.decodeSearch(Data(json.utf8))
        #expect(result?.total == 2 && result?.extensions.count == 2)
        #expect(result?.extensions[0].id == "ms-python.python" && result?.extensions[0].title == "Python")
        #expect(result?.extensions[1].title == "x" && result?.extensions[1].files.download == nil)
    }

    @Test func searchURLs() {
        #expect(OpenVSXClient.searchURL(query: "  ", offset: 0, size: 10)?.absoluteString.contains("sortBy=downloadCount") == true)
        #expect(OpenVSXClient.searchURL(query: "rust analyzer", offset: 30, size: 10)?.absoluteString.contains("query=rust%20analyzer") == true)
    }

    @Test func installAndUninstallVsix() async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ulna-ext-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        let pkg = work.appendingPathComponent("src/extension")
        try fm.createDirectory(at: pkg, withIntermediateDirectories: true)
        try #"{"name":"demo","publisher":"acme","version":"1.2.3","displayName":"Demo","description":"%desc%"}"#
            .write(to: pkg.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let vsix = work.appendingPathComponent("demo.vsix")
        let zip = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zip"), arguments: ["-qr", vsix.path, "extension"],
                                          directory: work.appendingPathComponent("src"), environment: nil, timeout: 20)
        #expect(zip?.succeeded == true)
        let store = ExtensionStore(root: work.appendingPathComponent("store"))
        let installed = try await store.install(vsix: vsix).get()
        #expect(installed.id == "acme.demo" && installed.description.isEmpty)
        #expect(store.installed().map(\.id) == ["acme.demo"])
        _ = try await store.install(vsix: vsix).get()   // reinstall replaces
        #expect(store.installed().count == 1)
        try store.uninstall(installed).get()
        #expect(store.installed().isEmpty)
    }
}
