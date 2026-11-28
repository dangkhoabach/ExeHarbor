import CryptoKit
import Foundation

/// Downloads one file to a temporary location with progress, then checks
/// its SHA-256 before anything else sees it.
public enum Downloader {
    public enum Failure: Error, Equatable, LocalizedError {
        case http(Int)
        case checksum(expected: String, actual: String)
        case host(String)

        public var errorDescription: String? {
            switch self {
            case .http(let code): "The server answered \(code)."
            case .checksum(let expected, let actual): "The file is not the expected one (SHA-256 \(actual), expected \(expected))."
            case .host(let host): "The download came from an unexpected server (\(host))."
            }
        }
    }

    /// - Parameter progress: called with the fraction done, 0...1, on any thread.
    /// - Parameter allowedHosts: when given, the server the download ends up
    ///   on after redirects must be one of these.
    public static func fetch(_ url: URL, sha256: String?, allowedHosts: [String]? = nil,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let (kept, response) = try await Session(progress: progress).download(url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: kept)
            throw Failure.http(http.statusCode)
        }
        if let allowedHosts {
            let host = response.url?.host ?? ""
            guard allowedHosts.contains(host) else {
                try? FileManager.default.removeItem(at: kept)
                throw Failure.host(host)
            }
        }
        if let sha256 {
            let actual = try sha256Hex(of: kept)
            guard actual == sha256.lowercased() else {
                try? FileManager.default.removeItem(at: kept)
                throw Failure.checksum(expected: sha256, actual: actual)
            }
        }
        progress(1)
        return kept
    }

    /// A session of its own per download: the async `download(from:delegate:)`
    /// never reports progress to its delegate, so the transfer goes through a
    /// download task whose session delegate does.
    private final class Session: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let progress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
        private var kept: URL?
        private var moveError: Error?

        init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

        func download(_ url: URL) async throws -> (URL, URLResponse) {
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                session.downloadTask(with: url).resume()
            }
        }

        private func finish(_ result: Result<(URL, URLResponse), Error>) {
            let continuation = lock.withLock { () -> CheckedContinuation<(URL, URLResponse), Error>? in
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(with: result)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }

        /// The file is removed when this returns, so it is moved here.
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let name = downloadTask.originalRequest?.url?.lastPathComponent ?? "download"
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + name)
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                lock.withLock { kept = destination }
            } catch {
                lock.withLock { moveError = error }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (file, moveError) = lock.withLock { (kept, self.moveError) }
            if let error = error ?? moveError {
                finish(.failure(error))
            } else if let file, let response = task.response {
                finish(.success((file, response)))
            } else {
                finish(.failure(URLError(.badServerResponse)))
            }
        }
    }

    public static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
