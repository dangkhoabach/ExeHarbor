import CoreServices
import Foundation

/// Calls back on the main queue when an entry right inside one of the folders
/// changes (added, removed, written), about two seconds after, once for the
/// changes of those seconds. Changes deeper down, such as a download into a
/// subfolder, are left out. FSEvents: nothing runs while nothing changes.
/// Unchecked: nothing changes after init, and the stream calls back on the main queue only.
final class FolderWatcher: @unchecked Sendable {
    let folders: [URL]
    private let watched: Set<String>
    private let onChange: @MainActor () -> Void
    private var stream: FSEventStreamRef?

    init?(folders: [URL], onChange: @escaping @MainActor () -> Void) {
        self.folders = folders
        self.onChange = onChange
        watched = Set(folders.map { $0.resolvingSymlinksInPath().path })
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = (unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []).prefix(count)
            // A folder's own events name it, with a slash at the end.
            guard changed.contains(where: { watcher.watched.contains($0.hasSuffix("/") ? String($0.dropLast()) : $0) }) else { return }
            MainActor.assumeIsolated { watcher.onChange() }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, folders.map(\.path) as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
