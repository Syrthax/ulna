import Foundation
import UlnaCore

/// A byte pipe to a peer (a child process in production, an in-memory pair in tests).
public protocol MessageTransport: AnyObject, Sendable {
    /// Raw byte chunks from the peer. Finishes when the peer closes or exits.
    var incoming: AsyncStream<Data> { get }
    func send(_ data: Data) throws
    func close()
}

public enum TransportError: Error, Sendable {
    case notRunning
    case writeFailed(String)
    case launchFailed(String)
}

/// How a child process ended.
public struct ProcessExit: Sendable, Equatable {
    public var status: Int32
    public var wasSignal: Bool
    public var wasRequested: Bool
}

/// Runs a child process and talks to it over stdin/stdout. Stderr goes to the log.
public final class ProcessTransport: MessageTransport, @unchecked Sendable {
    public let incoming: AsyncStream<Data>
    public let exited: AsyncStream<ProcessExit>
    public let name: String

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let incomingContinuation: AsyncStream<Data>.Continuation
    private let exitContinuation: AsyncStream<ProcessExit>.Continuation
    private let lock = NSLock()
    private var closeRequested = false

    public init(name: String, executable: URL, arguments: [String], environment: [String: String]?, directory: URL?) {
        self.name = name
        (incoming, incomingContinuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        (exited, exitContinuation) = AsyncStream.makeStream(of: ProcessExit.self, bufferingPolicy: .bufferingNewest(1))
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    public func start() throws(TransportError) {
        SignalGuard.ignoreSIGPIPE()
        let incomingContinuation = incomingContinuation
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                incomingContinuation.finish()
            } else {
                incomingContinuation.yield(data)
            }
        }
        let name = name
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                let text = String(decoding: data.prefix(4096), as: UTF8.self)
                Log.process.debug("[\(name, privacy: .public) stderr] \(text, privacy: .public)")
            }
        }
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            let requested = self.lock.withLock { self.closeRequested }
            self.exitContinuation.yield(ProcessExit(
                status: process.terminationStatus,
                wasSignal: process.terminationReason == .uncaughtSignal,
                wasRequested: requested
            ))
            self.exitContinuation.finish()
            incomingContinuation.finish()
        }
        do {
            try process.run()
            Log.process.info("Started \(name, privacy: .public) pid \(self.process.processIdentifier)")
        } catch {
            incomingContinuation.finish()
            exitContinuation.finish()
            throw .launchFailed(error.localizedDescription)
        }
    }

    public var isRunning: Bool { process.isRunning }
    public var processIdentifier: Int32 { process.processIdentifier }

    public func send(_ data: Data) throws {
        try lock.withLock {
            guard process.isRunning else { throw TransportError.notRunning }
            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: data)
            } catch {
                throw TransportError.writeFailed(error.localizedDescription)
            }
        }
    }

    /// Asks the process to stop: SIGTERM now, SIGKILL if it is still alive after a grace period.
    public func close() {
        let shouldTerminate: Bool = lock.withLock {
            defer { closeRequested = true }
            return !closeRequested && process.isRunning
        }
        try? stdinPipe.fileHandleForWriting.close()
        guard shouldTerminate else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.process.isRunning else { return }
            Log.process.notice("Killing unresponsive pid \(pid)")
            kill(pid, SIGKILL)
        }
    }

    deinit {
        if process.isRunning { process.terminate() }
    }
}

/// Writing to a pipe whose reader died raises SIGPIPE, which kills the app by default.
/// Ignoring it turns that into an ordinary write error.
public enum SignalGuard {
    private static let once: Void = { signal(SIGPIPE, SIG_IGN) }()
    public static func ignoreSIGPIPE() { _ = once }
}

/// Two connected in-memory transports, for tests.
public final class InMemoryTransport: MessageTransport, @unchecked Sendable {
    public let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private weak var peer: InMemoryTransport?
    private let lock = NSLock()
    private var closed = false

    private init() {
        (incoming, continuation) = AsyncStream.makeStream(of: Data.self)
    }

    public static func pair() -> (InMemoryTransport, InMemoryTransport) {
        let first = InMemoryTransport()
        let second = InMemoryTransport()
        first.peer = second
        second.peer = first
        return (first, second)
    }

    public func send(_ data: Data) throws {
        guard !lock.withLock({ closed }), let peer else { throw TransportError.notRunning }
        peer.continuation.yield(data)
    }

    public func close() {
        lock.withLock { closed = true }
        continuation.finish()
        peer?.continuation.finish()
    }
}
