import Foundation

/// Tells project code from library code, from a file path alone. A definition that lives in a package (installed
/// dependency, standard library, or anywhere outside the open folder) is described instead of opened.
public enum PackageOrigin {
    /// The package a file belongs to ("lodash", "requests", "Python standard library"), or nil when it is the
    /// project's own code.
    public static func name(of url: URL, root: URL?) -> String? {
        let parts = url.standardizedFileURL.pathComponents.filter { $0 != "/" }
        guard let root else { return named(in: parts) }
        let rootParts = root.standardizedFileURL.pathComponents.filter { $0 != "/" }
        if parts.count >= rootParts.count, Array(parts.prefix(rootParts.count)) == rootParts {
            // Inside the folder: only the part below it counts, so a project that lives under a "vendor" or "Pods"
            // directory isn't mistaken for a package.
            return named(in: Array(parts.dropFirst(rootParts.count)))
        }
        return named(in: parts) ?? "an external library (\(parts.dropLast().last ?? "outside this project"))"
    }

    public static func isPackage(_ url: URL, root: URL?) -> Bool { name(of: url, root: root) != nil }

    private static func named(in parts: [String]) -> String? {
        // JavaScript: the last node_modules wins (pnpm nests them); scopes take two components.
        if let at = parts.lastIndex(of: "node_modules"), at + 1 < parts.count - 1 {
            let first = parts[at + 1]
            if first.hasPrefix("@"), at + 2 < parts.count - 1 { return "\(first)/\(parts[at + 2])" }
            return first
        }
        // Python.
        if let at = parts.lastIndex(where: { $0 == "site-packages" || $0 == "dist-packages" }), at + 1 < parts.count {
            let first = parts[at + 1]
            return first.hasSuffix(".py") ? String(first.dropLast(3)) : first
        }
        if parts.contains(where: { $0.hasPrefix("python3") || $0 == "python" }), parts.contains("lib"),
           !parts.contains(".venv"), !parts.contains("venv") {
            return "Python standard library"
        }
        // Go module cache: pkg/mod/github.com/x/y@v1.2.3/...
        if let at = parts.lastIndex(of: "mod"), at > 0, parts[at - 1] == "pkg", at + 1 < parts.count - 1 {
            var path: [String] = []
            for part in parts[(at + 1)...] {
                if let marker = part.firstIndex(of: "@") { path.append(String(part[..<marker])); break }
                path.append(part)
            }
            return path.joined(separator: "/")
        }
        if parts.contains("go"), parts.contains("src"), parts.contains("GOROOT") || parts.contains("libexec") { return "Go standard library" }
        // Rust: ~/.cargo/registry/src/<index>/name-1.2.3/...
        if let at = parts.lastIndex(of: "registry"), at + 3 < parts.count, parts[at + 1] == "src" {
            return strippingVersion(parts[at + 3])
        }
        if parts.contains(".rustup") { return "Rust standard library" }
        // Swift packages.
        if let at = parts.lastIndex(of: "checkouts"), at + 1 < parts.count - 1 { return parts[at + 1] }
        // Ruby gems.
        if let at = parts.lastIndex(of: "gems"), at + 1 < parts.count - 1 { return strippingVersion(parts[at + 1]) }
        // CocoaPods, Carthage, PHP/Go vendoring.
        if let at = parts.lastIndex(of: "Pods"), at + 1 < parts.count - 1 { return parts[at + 1] }
        if let at = parts.lastIndex(of: "vendor"), at + 1 < parts.count - 1 {
            let next = parts[at + 1]
            if next.contains("."), at + 3 < parts.count { return parts[(at + 1)...(at + 3)].joined(separator: "/") }
            return at + 2 < parts.count - 1 ? "\(next)/\(parts[at + 2])" : next
        }
        // Language toolchains: Swift SDKs, Xcode, TypeScript's bundled lib files.
        if parts.contains("Xcode.app") || parts.contains("CommandLineTools") { return "Apple SDK" }
        return nil
    }

    private static func strippingVersion(_ folder: String) -> String {
        guard let dash = folder.lastIndex(of: "-"), folder[folder.index(after: dash)...].first?.isNumber == true else { return folder }
        return String(folder[..<dash])
    }
}
