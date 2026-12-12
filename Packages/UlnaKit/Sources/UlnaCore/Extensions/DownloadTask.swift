import Foundation

/// A pausable file download with progress. Pausing keeps what was already fetched (URLSession resume data).
public final class DownloadTask: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public enum Event: Sendable {
        /// 0...1, or `nil` while the size is unknown.
        case progress(Double?)
        /// The finished file, moved to a temporary location the receiver owns.
        case finished(URL)
        case failed(String)
    }

    private let lock = NSLock()
    private let url: URL
    private let handler: @Sendable (Event) -> Void
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var resumeData: Data?
    private var stopped = false

    public init(url: URL, handler: @escaping @Sendable (Event) -> Void) {
        self.url = url
        self.handler = handler
    }

    public func start() {
        lock.withLock {
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.downloadTask(with: url)
            self.task = task
            task.resume()
        }
    }

    public func pause() {
        lock.withLock {
            guard let task, !stopped else { return }
            stopped = true
            task.cancel { [weak self] data in
                self?.lock.withLock { self?.resumeData = data }
            }
        }
    }

    public func resume() {
        lock.withLock {
            guard let session, stopped else { return }
            stopped = false
            let next = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
            resumeData = nil
            task = next
            next.resume()
        }
    }

    public func cancel() {
        lock.withLock {
            stopped = true
            session?.invalidateAndCancel()
            session = nil
        }
    }

    // MARK: - URLSessionDownloadDelegate

    public func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard isCurrent(downloadTask) else { return }
        handler(.progress(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil))
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard isCurrent(downloadTask) else { return }
        // 206 Partial Content is what a resumed download is answered with.
        guard let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, (200...299).contains(status) else {
            handler(.failed("The download failed."))
            return
        }
        // `location` is deleted when this method returns, so take ownership now.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-\(UUID().uuidString).vsix")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            handler(.finished(kept))
        } catch {
            handler(.failed("Could not save the download: \(error.localizedDescription)"))
        }
        session.finishTasksAndInvalidate()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, isCurrent(task) else { return }
        handler(.failed("Download failed: \(error.localizedDescription)"))
        session.invalidateAndCancel()
    }

    /// Ignores callbacks from a task that was paused or replaced.
    private func isCurrent(_ candidate: URLSessionTask) -> Bool {
        lock.withLock { candidate === task && !stopped }
    }
}
