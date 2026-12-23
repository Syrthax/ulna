import Foundation
import UlnaCore

/// An error from a debug adapter, or from talking to one.
public struct DAPError: Error, Sendable, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }

    public static let connectionClosed = DAPError("The debugger stopped.")
    public static let timedOut = DAPError("The debugger didn’t answer in time.")
    public var description: String { message }
}

/// The Debug Adapter Protocol over a `Content-Length` framed transport (the same framing as LSP).
///
/// Same guarantees as `JSONRPCConnection`: every request completes (body, adapter error, timeout or
/// `connectionClosed`), malformed input is logged and dropped, and reverse requests always get a response.
public actor DAPConnection {
    public typealias EventHandler = @Sendable (_ event: String, _ body: JSONValue?) async -> Void
    /// Answers a reverse request (`runInTerminal`, `startDebugging`). nil body with `success: false` when unknown.
    public typealias ReverseRequestHandler = @Sendable (_ command: String, _ arguments: JSONValue?) async -> Result<JSONValue, DAPError>

    private let transport: MessageTransport
    private let name: String
    private var framer = MessageFramer()
    private var nextSeq = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]
    private var eventHandler: EventHandler?
    private var reverseHandler: ReverseRequestHandler?
    private var readTask: Task<Void, Never>?
    public private(set) var isClosed = false

    public init(transport: MessageTransport, name: String) {
        self.transport = transport
        self.name = name
    }

    public func setHandlers(event: EventHandler?, reverseRequest: ReverseRequestHandler?) {
        eventHandler = event
        reverseHandler = reverseRequest
    }

    public func start() {
        guard readTask == nil else { return }
        let stream = transport.incoming
        readTask = Task { [weak self] in
            for await chunk in stream {
                guard let self else { return }
                await self.receive(chunk)
            }
            await self?.didClose()
        }
    }

    /// Sends a request and returns the response's `body` (`.null` when it has none).
    public func request(_ command: String, arguments: JSONValue? = nil, timeout: Duration = .seconds(30)) async throws -> JSONValue {
        guard !isClosed else { throw DAPError.connectionClosed }
        let seq = nextSeq
        nextSeq += 1
        var message: [String: JSONValue] = ["seq": .int(seq), "type": "request", "command": .string(command)]
        if let arguments { message["arguments"] = arguments }
        let body = JSONValue.object(message).encoded()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            pending[seq] = continuation
            timeouts[seq] = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                await self?.fail(seq, with: .timedOut)
            }
            do {
                try transport.send(MessageFramer.frame(body))
            } catch {
                fail(seq, with: .connectionClosed)
            }
        }
    }

    public func close() {
        transport.close()
        didClose()
    }

    // MARK: - Internals

    private func fail(_ seq: Int, with error: DAPError) {
        timeouts.removeValue(forKey: seq)?.cancel()
        pending.removeValue(forKey: seq)?.resume(throwing: error)
    }

    private func receive(_ chunk: Data) async {
        for body in framer.append(chunk) {
            guard let message = JSONValue.decode(body), message.object != nil else {
                Log.lsp.error("[\(self.name, privacy: .public)] dropping malformed DAP message (\(body.count) bytes)")
                continue
            }
            await dispatch(message)
        }
    }

    private func dispatch(_ message: JSONValue) async {
        switch message["type"]?.string {
        case "response":
            guard let seq = message["request_seq"]?.int else { return }
            timeouts.removeValue(forKey: seq)?.cancel()
            guard let continuation = pending.removeValue(forKey: seq) else { return }
            if message["success"]?.bool == true {
                continuation.resume(returning: message["body"] ?? .null)
            } else {
                continuation.resume(throwing: DAPError(Self.errorText(message)))
            }
        case "event":
            guard let event = message["event"]?.string else { return }
            await eventHandler?(event, message["body"])
        case "request":
            guard let command = message["command"]?.string, let seq = message["seq"]?.int else { return }
            let handler = reverseHandler
            let arguments = message["arguments"]
            Task { [weak self] in
                let result = await handler?(command, arguments) ?? .failure(DAPError("Unsupported request \(command)"))
                await self?.respond(to: seq, command: command, with: result)
            }
        default:
            Log.lsp.debug("[\(self.name, privacy: .public)] ignoring DAP message without a known type")
        }
    }

    /// The adapter's own wording: `body.error.format` (with `{var}` filled in), else `message`.
    static func errorText(_ response: JSONValue) -> String {
        if let error = response["body"]?["error"], var format = error["format"]?.string {
            for (key, value) in error["variables"]?.object ?? [:] {
                format = format.replacingOccurrences(of: "{\(key)}", with: value.string ?? "")
            }
            return format
        }
        return response["message"]?.string ?? "The debugger reported an error."
    }

    private func respond(to seq: Int, command: String, with result: Result<JSONValue, DAPError>) {
        guard !isClosed else { return }
        let message: JSONValue
        switch result {
        case .success(let body):
            message = ["seq": .int(nextSeq), "type": "response", "request_seq": .int(seq), "success": true,
                       "command": .string(command), "body": body]
        case .failure(let error):
            message = ["seq": .int(nextSeq), "type": "response", "request_seq": .int(seq), "success": false,
                       "command": .string(command), "message": .string(error.message)]
        }
        nextSeq += 1
        do {
            try transport.send(MessageFramer.frame(message.encoded()))
        } catch {
            Log.lsp.error("[\(self.name, privacy: .public)] DAP send failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func didClose() {
        guard !isClosed else { return }
        isClosed = true
        readTask?.cancel()
        for (_, task) in timeouts { task.cancel() }
        timeouts.removeAll()
        let waiting = pending
        pending.removeAll()
        for (_, continuation) in waiting { continuation.resume(throwing: DAPError.connectionClosed) }
    }
}
