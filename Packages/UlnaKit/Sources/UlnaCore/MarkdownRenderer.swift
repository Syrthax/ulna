import Foundation
// swiftlint:disable identifier_name

/// Small, dependency-free Markdown to HTML converter for the editor's preview pane.
/// Covers headings, paragraphs, emphasis, code, lists (nested, task), block quotes, tables, rules, links and images.
/// Raw HTML in the source is escaped, never passed through, so a preview can't run anything.
public enum MarkdownRenderer {
    /// Renders `source` to an HTML fragment. `resolveImage` maps an image path to the `src` actually used.
    public static func html(_ source: String, resolveImage: @escaping (String) -> String = { $0 }) -> String {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var renderer = Renderer(resolveImage: resolveImage)
        return renderer.blocks(normalized.components(separatedBy: "\n"))
    }

    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private struct Renderer {
        let resolveImage: (String) -> String
        var stash: [String] = []

        // MARK: Blocks

        mutating func blocks(_ lines: [String], depth: Int = 0) -> String {
            var out = ""
            var i = 0
            guard depth < 12 else { return Markdown.escape(lines.joined(separator: "\n")) }
            while i < lines.count {
                let line = lines[i]
                if line.trimmingCharacters(in: .whitespaces).isEmpty { i += 1; continue }

                if let fence = Self.fenceOpen(line) {
                    var code: [String] = []
                    i += 1
                    while i < lines.count, !Self.isFenceClose(lines[i], marker: fence.marker) {
                        code.append(Self.stripIndent(lines[i], fence.indent))
                        i += 1
                    }
                    i += 1
                    let cls = fence.language.isEmpty ? "" : " class=\"language-\(Markdown.escape(fence.language))\""
                    out += "<pre><code\(cls)>\(Markdown.escape(code.joined(separator: "\n")))</code></pre>\n"
                    continue
                }
                if let (level, text) = Self.atxHeading(line) {
                    out += "<h\(level)>\(inline(text))</h\(level)>\n"
                    i += 1
                    continue
                }
                if Self.isRule(line) { out += "<hr>\n"; i += 1; continue }
                if Self.isQuote(line) {
                    var quoted: [String] = []
                    while i < lines.count, Self.isQuote(lines[i]) || (!quoted.isEmpty && Self.isLazy(lines[i])) {
                        quoted.append(Self.isQuote(lines[i]) ? Self.stripQuote(lines[i]) : lines[i])
                        i += 1
                    }
                    out += "<blockquote>\n\(blocks(quoted, depth: depth + 1))</blockquote>\n"
                    continue
                }
                if i + 1 < lines.count, line.contains("|"), Self.isTableDelimiter(lines[i + 1]) {
                    let (html, next) = table(lines, from: i)
                    out += html
                    i = next
                    continue
                }
                if Self.listMarker(line) != nil {
                    let (html, next) = list(lines, from: i, depth: depth)
                    out += html
                    i = next
                    continue
                }
                // Paragraph (with setext headings).
                var para: [String] = [line]
                i += 1
                while i < lines.count {
                    let next = lines[i]
                    if Self.isSetext(next, level: 1) || Self.isSetext(next, level: 2) {
                        let level = Self.isSetext(next, level: 1) ? 1 : 2
                        out += "<h\(level)>\(inline(para.joined(separator: "\n")))</h\(level)>\n"
                        para = []
                        i += 1
                        break
                    }
                    if Self.startsBlock(next) { break }
                    para.append(next)
                    i += 1
                }
                if !para.isEmpty { out += "<p>\(inline(para.joined(separator: "\n")))</p>\n" }
            }
            return out
        }

        mutating func list(_ lines: [String], from start: Int, depth: Int) -> (String, Int) {
            guard let first = Self.listMarker(lines[start]) else { return ("", start + 1) }
            let ordered = first.ordered
            let baseIndent = first.indent
            var items: [[String]] = []
            var i = start
            var loose = false
            while i < lines.count {
                let line = lines[i]
                if let marker = Self.listMarker(line), marker.indent == baseIndent, marker.ordered == ordered {
                    items.append([marker.text])
                    i += 1
                    continue
                }
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    // A blank line continues the list only if an indented line or sibling marker follows.
                    var j = i + 1
                    while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                    guard j < lines.count, !items.isEmpty else { break }
                    let next = lines[j]
                    let isSibling = Self.listMarker(next).map { $0.indent == baseIndent && $0.ordered == ordered } ?? false
                    if isSibling || Self.leadingSpaces(next) > baseIndent {
                        loose = true
                        for _ in i..<j { items[items.count - 1].append("") }
                        i = j
                        continue
                    }
                    break
                }
                guard !items.isEmpty else { break }
                if Self.leadingSpaces(line) > baseIndent {
                    items[items.count - 1].append(Self.stripIndent(line, baseIndent + 2))
                    i += 1
                } else if !Self.startsBlock(line) {
                    items[items.count - 1].append(line.trimmingCharacters(in: .whitespaces))
                    i += 1
                } else {
                    break
                }
            }
            let tag = ordered ? "ol" : "ul"
            var html = "<\(tag)>\n"
            for item in items {
                var itemLines = item
                var checkbox = ""
                if let head = itemLines.first {
                    if head.hasPrefix("[ ] ") { checkbox = "<input type=\"checkbox\" disabled> "; itemLines[0] = String(head.dropFirst(4)) }
                    else if head.hasPrefix("[x] ") || head.hasPrefix("[X] ") {
                        checkbox = "<input type=\"checkbox\" checked disabled> "
                        itemLines[0] = String(head.dropFirst(4))
                    }
                }
                var inner = blocks(itemLines, depth: depth + 1)
                if !loose, inner.hasPrefix("<p>"), let end = inner.range(of: "</p>\n") {
                    // Tight list: unwrap the first paragraph.
                    let text = inner[inner.index(inner.startIndex, offsetBy: 3)..<end.lowerBound]
                    inner = String(text) + String(inner[end.upperBound...])
                }
                html += "<li\(checkbox.isEmpty ? "" : " class=\"task\"")>\(checkbox)\(inner)</li>\n"
            }
            return (html + "</\(tag)>\n", i)
        }

        mutating func table(_ lines: [String], from start: Int) -> (String, Int) {
            let header = Self.cells(lines[start])
            let aligns = Self.cells(lines[start + 1]).map { cell -> String in
                let c = cell.trimmingCharacters(in: .whitespaces)
                if c.hasPrefix(":"), c.hasSuffix(":") { return " style=\"text-align:center\"" }
                if c.hasSuffix(":") { return " style=\"text-align:right\"" }
                if c.hasPrefix(":") { return " style=\"text-align:left\"" }
                return ""
            }
            func align(_ index: Int) -> String { index < aligns.count ? aligns[index] : "" }
            var html = "<table>\n<thead><tr>"
            for (index, cell) in header.enumerated() { html += "<th\(align(index))>\(inline(cell))</th>" }
            html += "</tr></thead>\n<tbody>\n"
            var i = start + 2
            while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                html += "<tr>"
                for (index, cell) in Self.cells(lines[i]).enumerated() { html += "<td\(align(index))>\(inline(cell))</td>" }
                html += "</tr>\n"
                i += 1
            }
            return (html + "</tbody></table>\n", i)
        }

        // MARK: Inline

        mutating func inline(_ text: String) -> String {
            stash = []
            var s = text
            // Code spans first: their contents are literal.
            s = Self.replace(#"(`+)([\s\S]+?)\1"#, in: s) { m, ns in
                self.keep("<code>\(Markdown.escape(ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)))</code>")
            }
            s = Markdown.escape(s)
            // Images, then links (labels are rendered recursively; results stashed so later rules can't touch them).
            s = Self.replace(#"!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;([^&]*)&quot;)?\)"#, in: s) { m, ns in
                let alt = ns.substring(with: m.range(at: 1))
                let src = self.resolveImage(Self.unescapeEntities(ns.substring(with: m.range(at: 2))))
                return self.keep("<img src=\"\(Self.attr(src))\" alt=\"\(Self.attr(alt))\">")
            }
            s = Self.replace(#"\[([^\]]+)\]\(([^)\s]+)(?:\s+"([^"]*)")?\)"#, in: s) { m, ns in
                let label = ns.substring(with: m.range(at: 1))
                let href = Self.unescapeEntities(ns.substring(with: m.range(at: 2)))
                guard Self.isSafeLink(href) else { return label }
                let inner = self.renderEmphasis(label)
                return self.keep("<a href=\"\(Self.attr(href))\">\(inner)</a>")
            }
            s = Self.replace(#"&lt;(https?://[^\s&]+)&gt;"#, in: s) { m, ns in
                let url = ns.substring(with: m.range(at: 1))
                return self.keep("<a href=\"\(Self.attr(url))\">\(url)</a>")
            }
            s = renderEmphasis(s)
            s = s.replacingOccurrences(of: "  \n", with: "<br>\n")
            // Restore stashed fragments (they may nest).
            for _ in 0..<4 where s.contains("\u{1}") {
                s = Self.replace("\u{1}(\\d+)\u{2}", in: s) { m, ns in
                    let index = Int(ns.substring(with: m.range(at: 1))) ?? -1
                    return self.stash.indices.contains(index) ? self.stash[index] : ""
                }
            }
            return s
        }

        func renderEmphasis(_ text: String) -> String {
            var s = text
            s = Self.replace(#"\*\*(?=\S)([\s\S]+?)(?<=\S)\*\*|__(?=\S)([\s\S]+?)(?<=\S)__"#, in: s) { m, ns in
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                return "<strong>\(ns.substring(with: r))</strong>"
            }
            s = Self.replace(#"\*(?=\S)([^*]+?)(?<=\S)\*|(?<![\w])_(?=\S)([^_]+?)(?<=\S)_(?![\w])"#, in: s) { m, ns in
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                return "<em>\(ns.substring(with: r))</em>"
            }
            s = Self.replace(#"~~(?=\S)([\s\S]+?)(?<=\S)~~"#, in: s) { m, ns in "<del>\(ns.substring(with: m.range(at: 1)))</del>" }
            return s
        }

        mutating func keep(_ html: String) -> String {
            stash.append(html)
            return "\u{1}\(stash.count - 1)\u{2}"
        }

        // MARK: Line classifiers

        static func replace(_ pattern: String, in text: String, with transform: (NSTextCheckingResult, NSString) -> String) -> String {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
            let ns = text as NSString
            var out = ""
            var last = 0
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                out += transform(match, ns)
                last = match.range.location + match.range.length
            }
            return out + ns.substring(from: last)
        }

        static func matches(_ pattern: String, _ text: String) -> NSTextCheckingResult? {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        }

        static func leadingSpaces(_ line: String) -> Int {
            var n = 0
            for ch in line { if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break } }
            return n
        }

        static func stripIndent(_ line: String, _ count: Int) -> String {
            var remaining = count
            var index = line.startIndex
            while remaining > 0, index < line.endIndex, line[index] == " " { index = line.index(after: index); remaining -= 1 }
            return String(line[index...])
        }

        static func fenceOpen(_ line: String) -> (marker: Character, indent: Int, language: String)? {
            let indent = leadingSpaces(line)
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let ch = t.first, ch == "`" || ch == "~", t.hasPrefix(String(repeating: ch, count: 3)) else { return nil }
            let language = String(t.drop { $0 == ch }).trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
            return (ch, indent, language)
        }

        static func isFenceClose(_ line: String, marker: Character) -> Bool {
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.count >= 3 && t.allSatisfy { $0 == marker }
        }

        static func atxHeading(_ line: String) -> (Int, String)? {
            guard let m = matches(#"^ {0,3}(#{1,6})\s+(.*?)\s*#*\s*$"#, line) else { return nil }
            let ns = line as NSString
            return (m.range(at: 1).length, ns.substring(with: m.range(at: 2)))
        }

        static func isRule(_ line: String) -> Bool { matches(#"^ {0,3}([-*_])( *\1){2,} *$"#, line) != nil }
        static func isQuote(_ line: String) -> Bool { line.drop { $0 == " " }.hasPrefix(">") }
        static func stripQuote(_ line: String) -> String {
            var s = Substring(line.drop { $0 == " " }.dropFirst())
            if s.first == " " { s = s.dropFirst() }
            return String(s)
        }
        static func isSetext(_ line: String, level: Int) -> Bool {
            matches(level == 1 ? #"^ {0,3}=+\s*$"# : #"^ {0,3}-+\s*$"#, line) != nil
        }
        static func isTableDelimiter(_ line: String) -> Bool {
            line.contains("-") && matches(#"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#, line) != nil
        }

        static func listMarker(_ line: String) -> (indent: Int, ordered: Bool, text: String)? {
            guard !isRule(line), let m = matches(#"^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$"#, line) else { return nil }
            let ns = line as NSString
            let marker = ns.substring(with: m.range(at: 2))
            return (leadingSpaces(ns.substring(with: m.range(at: 1))), marker.first?.isNumber == true, ns.substring(with: m.range(at: 3)))
        }

        static func startsBlock(_ line: String) -> Bool {
            line.trimmingCharacters(in: .whitespaces).isEmpty || fenceOpen(line) != nil || atxHeading(line) != nil
                || isRule(line) || isQuote(line) || listMarker(line) != nil
        }

        static func isLazy(_ line: String) -> Bool { !startsBlock(line) }

        static func cells(_ row: String) -> [String] {
            var t = row.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") { t.removeLast() }
            return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }

        // MARK: URLs

        static func isSafeLink(_ href: String) -> Bool {
            let lower = href.lowercased().trimmingCharacters(in: .whitespaces)
            return !(lower.hasPrefix("javascript:") || lower.hasPrefix("vbscript:") || lower.hasPrefix("data:"))
        }

        static func unescapeEntities(_ s: String) -> String {
            s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
        }

        static func attr(_ s: String) -> String {
            Markdown.escape(s).replacingOccurrences(of: "\"", with: "&quot;")
        }
    }

    private typealias Markdown = MarkdownRenderer
}
