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
    /// - Parameter resumeFolder: when given, an interrupted download leaves
    ///   its resume data there and the next call for the same URL continues
    ///   where it stopped instead of starting over.
    public static func fetch(_ url: URL, sha256: String?, allowedHosts: [String]? = nil, resumeFolder: URL? = nil,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let resumeFile = resumeFolder.map { $0.appendingPathComponent(resumeName(for: url)) }
        let (kept, response) = try await download(url, resumeFile: resumeFile, progress: progress)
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

    static func resumeName(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() + ".resume"
    }

    /// Continues from saved resume data when there is some; if the server no
    /// longer accepts it (the signed link of a GitHub asset expires), starts over.
    private static func download(_ url: URL, resumeFile: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> (URL, URLResponse) {
        let fm = FileManager.default
        let saved = resumeFile.flatMap { try? Data(contentsOf: $0) }
        if let resumeFile { try? fm.removeItem(at: resumeFile) }
        func keep(_ error: Error) {
            guard let resumeFile,
                  let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data else { return }
            try? fm.createDirectory(at: resumeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: resumeFile, options: .atomic)
        }
        if let saved {
            do {
                return try await Session(progress: progress).download(.resume(saved))
            } catch {
                keep(error)
                // Network down or cancelled: keep what there is and stop. Anything
                // else means the resume data is no good; fall through to a fresh start.
                if Task.isCancelled || (error as? URLError).map(isConnectivity) == true { throw error }
            }
        }
        do {
            return try await Session(progress: progress).download(.url(url))
        } catch {
            keep(error)
            throw error
        }
    }

    public static func isConnectivity(_ error: URLError) -> Bool {
        [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
         .dnsLookupFailed, .cancelled].contains(error.code)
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

        enum Source { case url(URL), resume(Data) }

        func download(_ source: Source) async throws -> (URL, URLResponse) {
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let task: URLSessionDownloadTask = switch source {
            case .url(let url): session.downloadTask(with: url)
            case .resume(let data): session.downloadTask(withResumeData: data)
            }
            // Cancelling the Swift task cancels the transfer and keeps its resume
            // data, which reaches the caller in the error's userInfo.
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { self.continuation = continuation }
                    task.resume()
                }
            } onCancel: {
                task.cancel(byProducingResumeData: { data in self.finishCancelled(resumeData: data) })
            }
        }

        private var cancelled = false

        /// A cancel ends here, with the resume data in the error as a failed
        /// transfer's would be, so the caller keeps it the same way.
        private func finishCancelled(resumeData: Data?) {
            lock.withLock { cancelled = true }
            var info: [String: Any] = [:]
            if let resumeData { info[NSURLSessionDownloadTaskResumeData] = resumeData }
            finish(.failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: info)))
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

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64,
                        expectedTotalBytes: Int64) {
            guard expectedTotalBytes > 0 else { return }
            progress(Double(fileOffset) / Double(expectedTotalBytes))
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
            let (file, moveError, cancelled) = lock.withLock { (kept, self.moveError, self.cancelled) }
            // A cancel is finished by its resume data handler.
            if (error as? URLError)?.code == .cancelled || cancelled { return }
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
