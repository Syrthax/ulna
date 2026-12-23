import Foundation

/// Settings shared between Macs through one JSON file (in iCloud Drive): who wrote it, when, the values, and the
/// installed extensions. The newest write wins; a Mac never re-applies its own write.
public struct SettingsSnapshot: Equatable, Sendable {
    public var device: String
    public var deviceName: String
    public var updated: Date
    /// Plain values only: strings, numbers and booleans.
    public var values: [String: SettingValue]
    /// `publisher.name` of every installed extension.
    public var extensions: [String]

    public init(device: String, deviceName: String, updated: Date, values: [String: SettingValue], extensions: [String]) {
        self.device = device
        self.deviceName = deviceName
        self.updated = updated
        self.values = values
        self.extensions = extensions
    }
}

public enum SettingValue: Equatable, Sendable {
    case string(String), bool(Bool), number(Double)

    /// From what `UserDefaults` returns; nil for anything else (arrays, data, dates are never synced).
    public init?(_ any: Any) {
        switch any {
        case let value as String: self = .string(value)
        case let value as NSNumber:
            // NSNumber hides Bool: check the CF type, or `true` would sync as 1.
            if CFGetTypeID(value) == CFBooleanGetTypeID() { self = .bool(value.boolValue) } else { self = .number(value.doubleValue) }
        default: return nil
        }
    }

    public var plist: Any {
        switch self {
        case .string(let value): value
        case .bool(let value): value
        case .number(let value): value
        }
    }

    var json: Any { plist }
}

public enum SettingsSync {
    public static let formatVersion = 1

    public static func encode(_ snapshot: SettingsSnapshot) -> Data? {
        let object: [String: Any] = [
            "version": formatVersion,
            "device": snapshot.device,
            "deviceName": snapshot.deviceName,
            "updated": snapshot.updated.timeIntervalSince1970,
            "values": snapshot.values.mapValues(\.json),
            "extensions": snapshot.extensions.sorted(),
        ]
        return try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    public static func decode(_ data: Data) -> SettingsSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["version"] as? Int ?? 0) <= formatVersion,
              let device = object["device"] as? String,
              let updated = object["updated"] as? Double,
              let raw = object["values"] as? [String: Any] else { return nil }
        return SettingsSnapshot(
            device: device, deviceName: object["deviceName"] as? String ?? "another Mac",
            updated: Date(timeIntervalSince1970: updated), values: raw.compactMapValues(SettingValue.init),
            extensions: (object["extensions"] as? [String] ?? []).filter { $0.contains(".") }
        )
    }

    /// Values the remote snapshot changes here, limited to `allowed` keys.
    public static func changes(from remote: SettingsSnapshot, local: [String: SettingValue], allowed: Set<String>) -> [String: SettingValue] {
        remote.values.filter { allowed.contains($0.key) && local[$0.key] != $0.value }
    }

    /// Extensions the other Mac has and this one doesn't (case-insensitive ids).
    public static func missingExtensions(remote: SettingsSnapshot, installed: [String]) -> [String] {
        let have = Set(installed.map { $0.lowercased() })
        return remote.extensions.filter { !have.contains($0.lowercased()) }
    }
}
