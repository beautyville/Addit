import Foundation

@Observable
final class AudioCacheService {
    var driveService: GoogleDriveService?
    /// When set, downloads route per-track to the owning album's cloud
    /// provider; `driveService` remains as a Google-only fallback.
    var cloudRouter: CloudServiceRouter?
    var activeAccountId: String?

    /// Live "Make Available Offline" progress per album, keyed by the
    /// album's Google folder ID. An entry exists only while a cache run
    /// is in flight; presence in this dictionary is what AlbumDetailView's
    /// toolbar progress ring uses to decide whether to render itself.
    /// Stored on the service (rather than as `@State` on the view) so the
    /// indicator survives navigating away from the album and back again
    /// while the underlying download Task continues running.
    var albumCacheProgress: [String: AlbumCacheProgress] = [:]

    /// Snapshot of an in-flight album cache run.
    struct AlbumCacheProgress: Equatable {
        var current: Int
        var total: Int
    }

    private let fileManager = FileManager.default

    /// Downloads in flight, keyed by the file they write: one per file,
    /// however many callers are waiting on it.
    private let downloads = SharedTasks<URL, Void>()

    private var cacheDirectory: URL {
        cacheDirectory(forAccount: activeAccountId)
    }

    /// `accountId`'s cache, whichever account is active. For work that crosses
    /// libraries — a removed album's kept copy moving its tracks into another
    /// account's — where `cacheDirectory` would answer for the wrong account.
    func cacheDirectory(forAccount accountId: String?) -> URL {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let base = caches.appendingPathComponent("AudioCache", isDirectory: true)
        let dir: URL
        if let accountId {
            dir = base.appendingPathComponent(accountId, isDirectory: true)
        } else {
            dir = base
        }
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// Clear cache for a specific account
    func clearCache(for accountId: String) throws {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("AudioCache", isDirectory: true)
            .appendingPathComponent(accountId, isDirectory: true)
        if fileManager.fileExists(atPath: dir.path) {
            try fileManager.removeItem(at: dir)
        }
    }

    func cachedFileURL(for track: Track) -> URL? {
        let url = cacheFilePath(for: track)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// `fileId`'s download, if it's on the phone: for an add that brings a
    /// file through the phone (into another cloud, or a local album), so one
    /// that's been played here goes straight up instead of coming down again.
    ///
    /// Looks in every account's cache — a file can be played from more than
    /// one library, and IDs never collide across drives. Only the download
    /// itself, `<fileId>.<ext>`: never a transcoded sibling (`removeTrack`) or
    /// anything else named after it, since what goes up has to be the file
    /// the drive holds. And only at `expectedSize`, the drive's own count when
    /// it gave one, which a part-written copy, or one replaced on the drive
    /// since it was played, doesn't match.
    func cachedDownload(of fileId: String, expectedSize: Int64?) -> URL? {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AudioCache", isDirectory: true)
        let accounts = ((try? fileManager.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        let prefix = "\(fileId)."
        for directory in [base] + accounts {
            for url in cachedFiles(of: fileId, in: directory)
            where !url.lastPathComponent.dropFirst(prefix.count).contains(".") {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                if let expectedSize, size != expectedSize { continue }
                return url
            }
        }
        return nil
    }

    func cacheTrack(_ track: Track) async throws -> URL {
        let destination = cacheFilePath(for: track)
        if fileManager.fileExists(atPath: destination.path) {
            return destination
        }

        // Route to the provider that owns this track's album; fall back to
        // the Google client for pre-router configurations.
        let client: (any CloudDriveService)? = {
            if let cloudRouter, let album = track.album {
                return cloudRouter.service(for: album)
            }
            return driveService
        }()
        guard let client else { throw CacheError.notConfigured }
        // Whoever asks for a file that's already on its way joins that
        // download rather than starting the file again: the gapless preload
        // and the prefetch both ask for the next track the moment one starts,
        // and a skip or a track boundary often asks for a file the preload
        // was still fetching. See `SharedTasks`.
        let fileId = track.googleFileId
        try await downloads.join(destination) {
            try await client.downloadFile(fileId: fileId, to: destination)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .audioCacheDidChange, object: nil)
            }
        }
        return destination
    }

    /// Stores an already-local audio file as the cached copy for `track` —
    /// e.g. a freshly exported split segment whose bytes were just uploaded,
    /// so playing the new track doesn't immediately re-download them.
    func storeCachedFile(for track: Track, from sourceURL: URL) throws {
        let destination = cacheFilePath(for: track)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: sourceURL, to: destination)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .audioCacheDidChange, object: nil)
        }
    }

    /// Delete **every** cached file belonging to `track`, not just the one path
    /// `cacheFilePath` would compute for it now.
    ///
    /// A track whose format `AVAudioFile` can't open gets a transcoded sibling
    /// written next to it — `<fileId>.converted.m4a`, by
    /// `AudioPlayerService.convertToCompatibleFormat` — and the extension
    /// recorded on the track can differ from what was actually written. Naming
    /// one file and deleting only that left the sibling behind: unreachable
    /// forever, and reported as an orphan by the cache inspector, which knows
    /// to strip `.converted` and so correctly blamed a track that was gone.
    /// Matching on the id prefix catches every variant.
    func removeTrack(_ track: Track) {
        removeCachedFiles(of: track.googleFileId, inAccount: activeAccountId)
    }

    /// Every cached file of `fileId` in `accountId`'s cache — the download
    /// and any transcoded sibling (see `removeTrack`).
    func removeCachedFiles(of fileId: String, inAccount accountId: String?) {
        for url in cachedFiles(of: fileId, in: cacheDirectory(forAccount: accountId)) {
            try? fileManager.removeItem(at: url)
        }
        NotificationCenter.default.post(name: .audioCacheDidChange, object: nil)
    }

    /// Hands what `oldFileId` has cached in `sourceAccountId`'s cache to
    /// `newFileId` in `accountId`'s cache — the download and any transcoded
    /// sibling, each keeping what follows the id (`.flac`, `.converted.m4a`),
    /// so a kept copy plays straight off the phone instead of downloading what
    /// was just uploaded. A move, not a copy: the old id names a file that's
    /// gone, so anything left under it could never be reached again.
    func moveCachedFiles(
        of oldFileId: String, from sourceAccountId: String?,
        to newFileId: String, inAccount accountId: String?
    ) {
        let destination = cacheDirectory(forAccount: accountId)
        let oldPrefix = "\(oldFileId)."
        for url in cachedFiles(of: oldFileId, in: cacheDirectory(forAccount: sourceAccountId)) {
            let suffix = url.lastPathComponent.dropFirst(oldPrefix.count)
            let target = destination.appendingPathComponent("\(newFileId).\(suffix)")
            try? fileManager.removeItem(at: target)
            if (try? fileManager.moveItem(at: url, to: target)) == nil {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    private func cachedFiles(of fileId: String, in directory: URL) -> [URL] {
        let prefix = "\(fileId)."
        let contents = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        return contents.filter { $0.lastPathComponent.hasPrefix(prefix) }
    }

    func clearCache() throws {
        if fileManager.fileExists(atPath: cacheDirectory.path) {
            try fileManager.removeItem(at: cacheDirectory)
        }
    }

    func cacheSize() -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func cacheFilePath(for track: Track) -> URL {
        // Prefer the original file's extension over MIME type, since Google Drive
        // sometimes reports incorrect MIME types (e.g. m4a files as audio/mpeg)
        let originalExt = (track.name as NSString).pathExtension.lowercased()
        let ext = originalExt.isEmpty ? fileExtension(for: track.mimeType) : originalExt
        return cacheDirectory.appendingPathComponent("\(track.googleFileId).\(ext)")
    }

    private func fileExtension(for mimeType: String) -> String {
        switch mimeType {
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a", "video/mp4": return "m4a"
        case "audio/aac": return "aac"
        case "audio/ogg": return "ogg"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        default: return "audio"
        }
    }
}

extension Notification.Name {
    static let audioCacheDidChange = Notification.Name("audioCacheDidChange")
}

enum CacheError: LocalizedError {
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Cache service not configured"
        }
    }
}
