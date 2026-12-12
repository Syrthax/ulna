import Foundation
import UlnaCore

/// A JSON-RPC error, from the peer or produced locally (timeout, closed connection).
public struct RPCError: Error, Sendable, Equatable, CustomStringConvertible {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static let methodNotFoundCode = -32601
    public static let requestCancelledCode = -32800
    public static func methodNotFound(_ method: String) -> RPCError {
        RPCError(code: methodNotFoundCode, message: "Unhandled method \(method)")
    }
    public static let timedOut = RPCError(code: -32001, message: "Request timed out")
    public static let connectionClosed = RPCError(code: -32002, message: "Connection closed")
    public static let cancelled = RPCError(code: requestCancelledCode, message: "Request cancelled")

    public var description: String { "RPCError(\(code)): \(message)" }
}

/// JSON-RPC 2.0 over a framed byte transport.
///
/// Guarantees: every request completes (result, peer error, timeout, cancellation, or `connectionClosed`);
/// malformed input is logged and dropped; peer requests always get a response so servers never hang on us.
public actor JSONRPCConnection {
    public typealias NotificationHandler = @Sendable (_ method: String, _ params: JSONValue?) async -> Void
    public typealias RequestHandler = @Sendable (_ method: String, _ params: JSONValue?) async -> Result<JSONValue, RPCError>

    private let transport: MessageTransport
    private let name: String
    private var framer = MessageFramer()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]
    private var notificationHandler: NotificationHandler?
    private var requestHandler: RequestHandler?
    private var readTask: Task<Void, Never>?
    public private(set) var isClosed = false

    public init(transport: MessageTransport, name: String) {
        self.transport = transport
        self.name = name
    }

    public func setHandlers(notification: NotificationHandler?, request: RequestHandler?) {
        notificationHandler = notification
        requestHandler = request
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

    /// Sends a request and waits for its result. Throws `RPCError` on every failure path.
    public func request(_ method: String, params: JSONValue? = nil, timeout: Duration = .seconds(30)) async throws -> JSONValue {
        guard !isClosed else { throw RPCError.connectionClosed }
        let id = nextID
        nextID += 1
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "id": .int(id), "method": .string(method)]
        if let params { message["params"] = params }
        let body = JSONValue.object(message).encoded()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: RPCError.cancelled)
                    return
                }
                pending[id] = continuation
                timeouts[id] = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    await self?.fail(id, with: .timedOut, notifyPeer: true)
                }
                do {
                    try transport.send(MessageFramer.frame(body))
                } catch {
                    fail(id, with: .connectionClosed, notifyPeer: false)
                }
            }
        } onCancel: {
            Task { await self.fail(id, with: .cancelled, notifyPeer: true) }
        }
    }

    public func notify(_ method: String, params: JSONValue? = nil) {
        guard !isClosed else { return }
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { message["params"] = params }
        send(.object(message))
    }

    public func close() {
        transport.close()
        didClose()
    }

    // MARK: - Internals

    private func send(_ message: JSONValue) {
        do {
            try transport.send(MessageFramer.frame(message.encoded()))
        } catch {
            Log.lsp.error("[\(self.name, privacy: .public)] send failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func fail(_ id: Int, with error: RPCError, notifyPeer: Bool) {
        timeouts.removeValue(forKey: id)?.cancel()
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
        if notifyPeer && !isClosed {
            notify("$/cancelRequest", params: ["id": .int(id)])
        }
    }

    private func receive(_ chunk: Data) async {
        for body in framer.append(chunk) {
            guard let message = JSONValue.decode(body), message.object != nil else {
                Log.lsp.error("[\(self.name, privacy: .public)] dropping malformed message (\(body.count) bytes)")
                continue
            }
            await dispatch(message)
        }
    }

    private func dispatch(_ message: JSONValue) async {
        let method = message["method"]?.string
        let id = message["id"]

        if let method, let id, id != .null {
            // Peer → us request. Answer off the read loop so a slow handler can't stall incoming messages.
            let handler = requestHandler
            let params = message["params"]
            Task { [weak self] in
                let result = await handler?(method, params) ?? .failure(.methodNotFound(method))
                await self?.respond(to: id, with: result)
            }
        } else if let method {
            await notificationHandler?(method, message["params"])
        } else if let id = id?.int {
            timeouts.removeValue(forKey: id)?.cancel()
            guard let continuation = pending.removeValue(forKey: id) else { return } // late reply after timeout
            if let error = message["error"] {
                continuation.resume(throwing: RPCError(
                    code: error["code"]?.int ?? -32603,
                    message: error["message"]?.string ?? "Unknown error",
                    data: error["data"]
                ))
            } else {
                continuation.resume(returning: message["result"] ?? .null)
            }
        } else {
            Log.lsp.debug("[\(self.name, privacy: .public)] ignoring message with no method or numeric id")
        }
    }

    private func respond(to id: JSONValue, with result: Result<JSONValue, RPCError>) {
        guard !isClosed else { return }
        switch result {
        case .success(let value):
            send(["jsonrpc": "2.0", "id": id, "result": value])
        case .failure(let error):
            send(["jsonrpc": "2.0", "id": id, "error": [
                "code": .int(error.code), "message": .string(error.message), "data": error.data ?? .null,
            ]])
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
        for (_, continuation) in waiting { continuation.resume(throwing: RPCError.connectionClosed) }
    }
}
