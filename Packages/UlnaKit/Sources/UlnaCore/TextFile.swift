import Foundation

/// The line terminator a file predominantly uses.
public enum LineEnding: String, Sendable, Codable {
    case lf = "\n"
    case crlf = "\r\n"

    public var label: String { self == .lf ? "LF" : "CRLF" }

    /// Detects the dominant terminator; files with none default to LF.
    public static func detect(in text: String) -> LineEnding {
        var crlf = 0
        var lf = 0
        var previous: UInt16 = 0
        for unit in text.utf16.prefix(1_000_000) {
            if unit == 0x0A { if previous == 0x0D { crlf += 1 } else { lf += 1 } }
            previous = unit
        }
        return crlf > lf ? .crlf : .lf
    }
}

public enum TextFileError: Error, LocalizedError, Sendable {
    case binary(URL)
    case tooLarge(URL, Int)
    case unreadable(URL, String)
    case unwritable(URL, String)

    public var errorDescription: String? {
        switch self {
        case .binary(let url): "“\(url.lastPathComponent)” looks like a binary file."
        case .tooLarge(let url, let size):
            "“\(url.lastPathComponent)” is too large to open (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))."
        case .unreadable(let url, let reason): "Couldn’t open “\(url.lastPathComponent)”: \(reason)"
        case .unwritable(let url, let reason): "Couldn’t save “\(url.lastPathComponent)”: \(reason)"
        }
    }
}

/// A decoded text file.
public struct TextFile: Sendable {
    public var text: String
    public var encoding: String.Encoding
    public var lineEnding: LineEnding
    public var modificationDate: Date?

    /// Files larger than this are refused rather than risk hanging the UI.
    public static let maxSize = 50 * 1024 * 1024

    public static func read(_ url: URL) throws(TextFileError) -> TextFile {
        let data: Data
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attributes?[.size] as? Int, size > maxSize { throw .tooLarge(url, size) }
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw .unreadable(url, error.localizedDescription)
        }
        // A NUL byte in the first 8 KB means binary, the same heuristic git uses.
        if data.prefix(8192).contains(0) { throw .binary(url) }

        let encoding: String.Encoding
        let text: String
        if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
            encoding = .utf8
        } else if let latin = String(data: data, encoding: .isoLatin1) {
            text = latin
            encoding = .isoLatin1
        } else {
            throw .unreadable(url, "unknown text encoding")
        }
        return TextFile(
            text: text,
            encoding: encoding,
            lineEnding: LineEnding.detect(in: text),
            modificationDate: attributes?[.modificationDate] as? Date
        )
    }

    /// Writes atomically (temp file + rename), so a crash mid-save never truncates the original.
    public static func write(_ text: String, to url: URL, encoding: String.Encoding) throws(TextFileError) {
        guard let data = text.data(using: encoding, allowLossyConversion: false)
            ?? text.data(using: .utf8) else {
            throw .unwritable(url, "the text can’t be encoded")
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw .unwritable(url, error.localizedDescription)
        }
    }

    public static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
