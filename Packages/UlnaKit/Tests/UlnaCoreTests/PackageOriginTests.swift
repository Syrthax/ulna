import Foundation
import Testing
@testable import UlnaCore

@Suite struct PackageOriginTests {
    private let root = URL(fileURLWithPath: "/Users/me/app")

    private func name(_ path: String) -> String? { PackageOrigin.name(of: URL(fileURLWithPath: path), root: root) }

    @Test func projectFilesAreNotPackages() {
        #expect(name("/Users/me/app/src/util.ts") == nil)
        #expect(name("/Users/me/app/Sources/App/Model.swift") == nil)
    }

    @Test func nodeModules() {
        #expect(name("/Users/me/app/node_modules/lodash/lodash.js") == "lodash")
        #expect(name("/Users/me/app/node_modules/@types/node/index.d.ts") == "@types/node")
        #expect(name("/Users/me/app/node_modules/.pnpm/a@1/node_modules/a/index.js") == "a")
    }

    @Test func python() {
        #expect(name("/Users/me/app/.venv/lib/python3.12/site-packages/requests/api.py") == "requests")
        #expect(name("/opt/homebrew/lib/python3.12/os.py") == "Python standard library")
    }

    @Test func otherEcosystems() {
        #expect(name("/Users/me/go/pkg/mod/github.com/gin-gonic/gin@v1.9.0/gin.go") == "github.com/gin-gonic/gin")
        #expect(name("/Users/me/.cargo/registry/src/index.crates.io-abc/serde-1.0.200/src/lib.rs") == "serde")
        #expect(name("/Users/me/app/.build/checkouts/Alamofire/Source/A.swift") == "Alamofire")
    }

    @Test func outsideTheFolderIsExternal() {
        #expect(name("/Users/me/other/lib/x.c")?.hasPrefix("an external library") == true)
    }
}
