import Foundation
import UlnaCore

/// Splits a byte stream into `Content-Length` framed messages (LSP base protocol).
/// Garbage (e.g. a server printing to stdout by mistake) is skipped until the next valid header.
public struct MessageFramer: Sendable {
    public static let maxMessageSize = 64 * 1024 * 1024
    private static let maxHeaderSize = 8 * 1024
    private static let separator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]

    private var buffer: [UInt8] = []

    public init() {}

    public static func frame(_ body: Data) -> Data {
        var data = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        data.append(body)
        return data
    }

    /// Appends bytes and returns every complete message body now available.
    public mutating func append(_ data: Data) -> [Data] {
        buffer.append(contentsOf: data)
        var messages: [Data] = []
        while true {
            guard let headerEnd = Self.find(Self.separator, in: buffer) else {
                if buffer.count > Self.maxHeaderSize * 8 {
                    let dropped = buffer.count
                    Log.lsp.error("Framer: no header in \(dropped) bytes; dropping")
                    buffer.removeAll(keepingCapacity: true)
                }
                break
            }
            let header = String(decoding: buffer[0..<headerEnd], as: UTF8.self)
            let bodyStart = headerEnd + Self.separator.count
            guard let length = Self.contentLength(in: header),
                  length >= 0, length <= Self.maxMessageSize else {
                Log.lsp.error("Framer: bad header \(header.prefix(80), privacy: .public); resyncing")
                buffer.removeFirst(bodyStart)
                continue
            }
            guard buffer.count - bodyStart >= length else { break }
            messages.append(Data(buffer[bodyStart..<(bodyStart + length)]))
            buffer.removeFirst(bodyStart + length)
        }
        return messages
    }

    private static func contentLength(in header: String) -> Int? {
        for line in header.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        var index = 0
        let last = haystack.count - needle.count
        while index <= last {
            if haystack[index] == needle[0] {
                var match = true
                for offset in 1..<needle.count where haystack[index + offset] != needle[offset] {
                    match = false
                    break
                }
                if match { return index }
            }
            index += 1
        }
        return nil
    }
}
