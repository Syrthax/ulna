import Foundation

/// Outcome of a finished child process.
public struct ProcessResult: Sendable {
    public let status: Int32
    public let output: String
    public let error: String
    public let timedOut: Bool
    public var succeeded: Bool { status == 0 && !timedOut }
}

/// Runs a child process to completion without a shell, off the main thread, with a hard timeout.
public enum ProcessRunner {
    /// Returns `nil` when the executable could not be launched at all.
    public static func run(
        _ executable: URL, arguments: [String], directory: URL?, environment: [String: String]?, timeout: TimeInterval
    ) async -> ProcessResult? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runBlocking(executable, arguments, directory, environment, timeout))
            }
        }
    }

    private static func runBlocking(
        _ executable: URL, _ arguments: [String], _ directory: URL?, _ environment: [String: String]?, _ timeout: TimeInterval
    ) -> ProcessResult? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let environment { process.environment = environment }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        let out = LockedData()
        let err = LockedData()
        let outDone = DispatchSemaphore(value: 0)
        let errDone = DispatchSemaphore(value: 0)
        func drain(_ pipe: Pipe, into data: LockedData, done: DispatchSemaphore) {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    done.signal()
                } else {
                    data.append(chunk)
                }
            }
        }
        drain(outPipe, into: out, done: outDone)
        drain(errPipe, into: err, done: errDone)
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            Log.process.error("Launch failed for \(executable.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        }
        // A grandchild (credential helper, ssh) can keep a pipe open after git exits: don't wait forever.
        _ = outDone.wait(timeout: .now() + 2)
        _ = errDone.wait(timeout: .now() + 0.5)
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        return ProcessResult(
            status: process.isRunning ? -1 : process.terminationStatus,
            output: String(decoding: out.value, as: UTF8.self),
            error: String(decoding: err.value, as: UTF8.self),
            timedOut: timedOut
        )
    }
}
