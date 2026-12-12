import Foundation

/// Decides whether and when to restart a crashed child process.
/// Exponential backoff; gives up after `maxCrashes` within `window` so a crash loop can't burn the CPU.
public struct RestartPolicy: Sendable, Equatable {
    public var maxCrashes: Int
    public var window: TimeInterval
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    private var crashes: [Date] = []

    public init(maxCrashes: Int = 5, window: TimeInterval = 180, baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 10) {
        self.maxCrashes = maxCrashes
        self.window = window
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    /// Records a crash at `now`. Returns the delay before restarting, or `nil` to give up.
    public mutating func recordCrash(at now: Date = Date()) -> TimeInterval? {
        crashes = crashes.filter { now.timeIntervalSince($0) < window }
        crashes.append(now)
        guard crashes.count <= maxCrashes else { return nil }
        let exponent = Double(crashes.count - 1)
        return min(baseDelay * pow(2, exponent), maxDelay)
    }

    public var recentCrashCount: Int { crashes.count }

    public mutating func reset() { crashes.removeAll() }
}
