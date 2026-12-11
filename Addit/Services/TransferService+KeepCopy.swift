import Foundation
import SwiftData

extension Notification.Name {
    /// A removed album is about to become its kept copy. `object` is the
    /// album's `persistentModelID`; `userInfo["leaving"]` the ids of the
    /// tracks being deleted, which a page showing the album stops drawing.
    static let albumBecomingKeptCopy = Notification.Name("albumBecomingKeptCopy")
}

/// Where a removed album's kept copy goes: the Local Library, or a folder in
/// one account's cloud.
enum KeepCopyDestination: Equatable {
    case local
    /// In `parentId` — picked in "Duplicate to…"'s folder picker, "root" at
    /// the top — and starred when picked at the top of the Starred tab, which
    /// is a flag rather than a folder.
    case cloud(AccountProvider, email: String, parentId: String, starred: Bool)

    var name: String {
        switch self {
        case .local: return "Local Library"
        case .cloud(let provider, _, _, _): return provider.displayName
        }
    }
}

/// A kept copy for a cloud, once the account is known and before the folder
/// is: what "Duplicate to…"'s folder picker is up for.
struct KeepCopyFolderRequest: Identifiable {
    let id = UUID()
    let source: KeepCopySource
    let provider: AccountProvider
    let email: String
    let services: KeepCopyServices
}

/// A removed album as the phone still has it: everything its kept copy is made
/// from, read while the album's own account is the active one.
///
/// Read up front because the audio and artwork caches are per account, and a
/// copy kept in another account of the same cloud switches to that account —
/// after which both caches answer for it, and this album's files can only be
/// reached by the paths taken here.
struct KeepCopySource {
    struct Item {
        let track: Track
        /// The track's download in the audio cache.
        let file: URL
        /// The id the cache files it under: the file that's gone.
        let oldFileId: String
        /// What the copy calls it — the track's own name, made unique in the
        /// album: a Drive folder can hold two files of one name, a folder on
        /// disk or in OneDrive can't, and the running order goes by name.
        let name: String
        let mimeType: String
        let bytes: Int64
    }

    let album: Album
    /// The tracks with a download, in the album's order.
    let items: [Item]
    /// The copy's running order, as `.addit-data` keeps it: `items`' names,
    /// with the album's disc markers where they fall.
    let tracklist: [String]
    /// The cover at its original size, from the artwork cache.
    let cover: URL?
    let oldCoverFileId: String?
    /// The account whose caches hold `items` and `cover`.
    let sourceAccountId: String?

    /// `name`, or `name 2`, `name 3`… — the first not in `taken`, which it
    /// joins. Compared without case, since OneDrive and the Files app do.
    static func unique(_ name: String, taken: inout Set<String>) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            number += 1
        }
        taken.insert(candidate.lowercased())
        return candidate
    }
}

/// Everything a kept copy touches, handed over whole so the job never reaches
/// back into the page that started it: switching accounts rebuilds the screen,
/// and the page goes with it.
struct KeepCopyServices {
    let auth: CloudAuthCoordinator
    let router: CloudServiceRouter
    let cache: AudioCacheService
    let art: AlbumArtService
    let player: AudioPlayerService
    let context: ModelContext
}

enum KeepCopyError: LocalizedError {
    /// The chosen account couldn't be made its cloud's in-use one — its
    /// sign-in was cancelled, or didn't go through.
    case accountUnavailable(String)
    case trackFailed(String, Error)

    var errorDescription: String? {
        switch self {
        case .accountUnavailable(let email):
            return "Couldn't switch to \(email)."
        case .trackFailed(let name, let error):
            let reason = error.localizedDescription
            return "\((name as NSString).deletingPathExtension) didn't upload: "
                + (reason.hasSuffix(".") ? reason : reason + ".")
        }
    }
}

/// Keeping a removed album — its folder deleted, or no longer shared — from
/// the tracks the phone has downloaded, as a background transfer.
///
/// **The removed album becomes the copy** (`adopt`) rather than a new album
/// appearing beside it: its page may be on screen, and deleting a model a view
/// is showing traps the moment the view reads it. Becoming the copy also keeps
/// what the store knows and the files don't — waveforms, lengths, hidden
/// tracks, the album's place in its library when the copy stays in that
/// library — and lets the downloads *move* to the copy instead of being stored
/// twice.
///
/// **All or nothing.** The downloads are the only copy of these tracks left,
/// so nothing of the album changes until the whole copy is in place: a track
/// that won't upload sends the partial folder to the trash and leaves the
/// album exactly as it was, for another try.
extension TransferService {
    func keepCopy(
        _ source: KeepCopySource, to destination: KeepCopyDestination, using services: KeepCopyServices
    ) {
        let albumId = source.album.googleFolderId
        let albumName = source.album.name
        Task {
            guard let jobId = await begin(
                albumId: albumId, albumName: albumName,
                kind: .keepCopy(destinationName: destination.name)
            ) else { return }
            defer { finish(jobId) }
            // Removed from the library while it waited its turn.
            guard !source.album.isDeleted else { return }

            do {
                switch destination {
                case .local:
                    try await keepLocally(source, jobId: jobId, services: services)
                case .cloud(let provider, let email, let parentId, let starred):
                    try await keepInCloud(
                        source, provider: provider, email: email, parentId: parentId, starred: starred,
                        jobId: jobId, services: services
                    )
                }
            } catch {
                #if DEBUG
                print("[KeepCopy] \(albumName) → \(destination.name) failed: \(error)")
                #endif
                let reason = error.localizedDescription
                failures[albumId] = Failure(
                    title: "Couldn't Keep a Copy",
                    message: (reason.hasSuffix(".") ? reason : reason + ".")
                        + " Nothing was changed: the album and the tracks saved on this iPhone are as they were."
                )
            }
        }
    }

    /// A copy for an account that isn't its cloud's in-use one. The folder
    /// picker browses the in-use account, so the chosen one becomes it first.
    /// That rebuilds the screen and the page that asked goes with it, so the
    /// screen asks where the copy goes (`keepCopyAwaitingFolder`), over the
    /// library the copy will land in.
    ///
    /// A switch that doesn't go through, such as a cancelled sign-in, changes
    /// nothing. The album's page comes back and offers again.
    func switchAccount(
        thenChooseFolderFor source: KeepCopySource, in provider: AccountProvider,
        account email: String, using services: KeepCopyServices
    ) {
        Task {
            let accounts = services.auth.accountManager
            await services.auth.switchAccount(to: email)
            guard accounts.activeEmail(for: provider)?.lowercased() == email.lowercased() else { return }
            Self.showLibrary(provider.storageSource)
            // Not while the sign-in sheet is still on its way out: a sheet
            // asked for over a leaving one can be dropped.
            try? await Task.sleep(for: .seconds(FlatSlideAnimator.duration + 0.25))
            keepCopyAwaitingFolder = KeepCopyFolderRequest(
                source: source, provider: provider, email: email, services: services
            )
        }
    }

    // MARK: - Local Library

    private func keepLocally(_ source: KeepCopySource, jobId: UUID, services: KeepCopyServices) async throws {
        // `Album.localDirectoryURL`'s layout: the folder id is `local_` + the
        // directory's name.
        let directoryName = UUID().uuidString
        let folder = "LocalAlbums/\(directoryName)"
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder, isDirectory: true)

        // Copies, and the album untouched until every one is in place. On APFS
        // a copy is a clone: no time, and no second helping of space before
        // the originals go.
        var kept: [String: KeptTrack] = [:]
        var coverPath: String?
        var fileNames: Set<String> = ["cover.jpg"]
        do {
            for (index, item) in source.items.enumerated() {
                update(jobId, current: index, total: source.items.count, detail: item.name)
                // A name is free to hold a slash in Drive; on disk it's a folder.
                let fileName = KeepCopySource.unique(
                    item.name.replacingOccurrences(of: "/", with: "-"), taken: &fileNames
                )
                try await Self.copyFile(item.file, to: directory.appendingPathComponent(fileName))
                kept[item.oldFileId] = KeptTrack(
                    fileId: "local_\(UUID().uuidString)", name: item.name, localPath: "\(folder)/\(fileName)"
                )
            }
            if let cover = source.cover {
                try await Self.copyFile(cover, to: directory.appendingPathComponent("cover.jpg"))
                coverPath = "\(folder)/cover.jpg"
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        update(jobId, current: source.items.count, total: source.items.count, detail: "")
        guard !source.album.isDeleted else {
            try? FileManager.default.removeItem(at: directory)
            return
        }

        adopt(
            source, folderId: "local_\(directoryName)",
            storageSource: .localStorage, accountId: nil,
            tracks: kept, tracklist: source.tracklist, services: services
        ) { album in
            album.additDataFileId = nil
            album.coverFileId = nil
            album.coverMimeType = nil
            album.coverModifiedTime = nil
            album.coverUpdatedAt = nil
            album.localCoverPath = coverPath
        }

        // The album plays from its own folder now; the downloads it played
        // from are under ids that name nothing.
        for item in source.items {
            services.cache.removeCachedFiles(of: item.oldFileId, inAccount: source.sourceAccountId)
        }
        services.art.invalidateImage(for: source.oldCoverFileId, inAccount: source.sourceAccountId)
        Self.showLibrary(.localStorage)
    }

    // MARK: - A cloud

    private func keepInCloud(
        _ source: KeepCopySource, provider: AccountProvider, email: String,
        parentId: String, starred: Bool, jobId: UUID, services: KeepCopyServices
    ) async throws {
        // Uploads go out as the cloud's in-use account, so the chosen account
        // has to be it. It already is, since the folder was picked in it,
        // unless the account was changed while this job waited its turn: then
        // the job switches back. That rebuilds the screen and this album's
        // page goes, which is why everything needed was read before this point.
        let accounts = services.auth.accountManager
        if accounts.activeEmail(for: provider)?.lowercased() != email.lowercased() {
            update(jobId, current: 0, total: 0, detail: "Switching to \(email)")
            await services.auth.switchAccount(to: email)
            guard accounts.activeEmail(for: provider)?.lowercased() == email.lowercased() else {
                throw KeepCopyError.accountUnavailable(email)
            }
            // The switch made that account the active one, so its cloud is the
            // library to look at — the copy lands there — and the caches,
            // which follow the active account, agree with what's on screen.
            Self.showLibrary(provider.storageSource)
        }
        let service = services.router.service(for: provider.storageSource)
        let accountId = AccountManager.storageIdentifier(for: email)
        var coverData: Data?
        if let cover = source.cover {
            coverData = try await Self.contents(of: cover)
        }

        // Bytes, so the ring moves with the uploads; a track of unknown size
        // still counts for something.
        let weights = source.items.map { max($0.bytes, 1) }
        let coverWeight = Int64(coverData?.count ?? 0)
        let total = weights.reduce(0, +) + coverWeight
        update(jobId, current: 0, total: Int(total), detail: source.album.name)

        let folder = try await service.createFolder(name: source.album.name, inParent: parentId)
        if starred {
            try? await service.setStarred(fileId: folder.id, starred: true)
        }
        var kept: [String: KeptTrack] = [:]
        let tracklist: [String]
        let additItem: DriveItem
        var coverItem: DriveItem?
        do {
            var done: Int64 = 0
            for (item, weight) in zip(source.items, weights) {
                update(jobId, current: Int(done), total: Int(total), detail: item.name)
                let base = done
                let file: DriveItem
                do {
                    let data = try await Self.contents(of: item.file)
                    // Strong on purpose: this service lives as long as the app.
                    file = try await service.createFile(
                        name: item.name, mimeType: item.mimeType, inFolder: folder.id, data: data
                    ) { sent in
                        Task { @MainActor in
                            self.advance(jobId, to: Int(base + min(sent, weight)))
                        }
                    }
                } catch {
                    throw KeepCopyError.trackFailed(item.name, error)
                }
                kept[item.oldFileId] = KeptTrack(
                    fileId: file.id, name: file.name, modifiedTime: file.modifiedTime
                )
                done += weight
            }

            if let coverData {
                update(jobId, current: Int(done), total: Int(total), detail: "cover.jpg")
                coverItem = try await service.createFile(
                    name: "cover.jpg", mimeType: "image/jpeg", inFolder: folder.id, data: coverData
                )
            }

            // The order under the names the files landed as — OneDrive tidies
            // characters it won't store.
            var landed: [String: String] = [:]
            for item in source.items {
                if let file = kept[item.oldFileId] { landed[item.name] = file.name }
            }
            tracklist = source.tracklist.map { landed[$0] ?? $0 }
            additItem = try await service.createFile(
                name: ".addit-data", mimeType: "application/json", inFolder: folder.id,
                data: try JSONEncoder().encode(
                    AdditMetadata(tracklist: tracklist, artist: source.album.artistName)
                )
            )
            // The blurb is the folder's own description, and a sync copies that
            // back over the album's — so it goes up with everything else, or
            // the first sync of the copy would wipe it.
            if let blurb = source.album.albumDescription, !blurb.isEmpty {
                try await service.setDescription(blurb, fileId: folder.id)
            }
        } catch {
            // The partial copy goes to the trash; the album is as it was.
            try? await service.deleteFile(fileId: folder.id)
            throw error
        }

        // Removed from the library while it uploaded: whoever did that didn't
        // want it any more, so neither is the copy wanted.
        guard !source.album.isDeleted else {
            try? await service.deleteFile(fileId: folder.id)
            return
        }

        adopt(
            source, folderId: folder.id, storageSource: provider.storageSource, accountId: accountId,
            tracks: kept, tracklist: tracklist, services: services
        ) { album in
            // OneDrive renames a folder whose name is taken.
            album.name = folder.name
            album.additDataFileId = additItem.id
            album.localCoverPath = nil
            album.coverFileId = coverItem?.id
            album.coverMimeType = coverItem == nil ? nil : "image/jpeg"
            album.coverModifiedTime = coverItem?.modifiedTime
            album.coverUpdatedAt = coverItem == nil ? nil : .now
        }

        // The downloads move to the copy, under its ids and its account, so it
        // plays from the phone without fetching what was just uploaded; the
        // cover too.
        for item in source.items {
            guard let file = kept[item.oldFileId] else { continue }
            services.cache.moveCachedFiles(
                of: item.oldFileId, from: source.sourceAccountId, to: file.fileId, inAccount: accountId
            )
        }
        if let coverData, let coverItem {
            services.art.storeImageData(coverData, for: coverItem.id, inAccount: accountId)
        }
        services.art.invalidateImage(for: source.oldCoverFileId, inAccount: source.sourceAccountId)
        services.art.bumpRefreshToken(for: folder.id)

        // Show the library the copy is in, as a duplicate does.
        _ = services.auth.selectProvider(provider)
        Self.showLibrary(provider.storageSource)
    }

    // MARK: - Becoming the copy

    /// Who a kept track is now.
    private struct KeptTrack {
        let fileId: String
        let name: String
        var modifiedTime: String? = nil
        var localPath: String? = nil
    }

    /// Turns the removed album into its kept copy, in place: new folder, new
    /// file ids, the copy's order, and `fill` for what differs between a cloud
    /// and the Local Library (the cover, `.addit-data`). Tracks the phone never
    /// had go — there's nothing of them left to keep.
    private func adopt(
        _ source: KeepCopySource, folderId: String, storageSource: StorageSource, accountId: String?,
        tracks kept: [String: KeptTrack], tracklist: [String], services: KeepCopyServices,
        fill: (Album) -> Void
    ) {
        let album = source.album
        let context = services.context

        // The player holds these tracks, by id; every id is about to change or
        // go. If one is playing, it stops, as it would for a deleted album.
        services.player.forget(trackIds: Set(album.tracks.map(\.googleFileId)))

        // A page showing this album lets go of the tracks about to be deleted
        // before they are, rather than drawing them once more after.
        let leaving = Set(album.tracks.map(\.googleFileId)).subtracting(kept.keys)
        NotificationCenter.default.post(
            name: .albumBecomingKeptCopy, object: album.persistentModelID,
            userInfo: ["leaving": leaving]
        )
        for track in Array(album.tracks) where leaving.contains(track.googleFileId) {
            context.delete(track)
        }

        // Staying in its library — its own account's cloud — keeps its place.
        // Anywhere else it goes on the end, out of any library folder, since
        // those belong to one library.
        if album.storageSource != storageSource || album.accountId != accountId {
            let albums = (try? context.fetch(FetchDescriptor<Album>())) ?? []
            let folders = (try? context.fetch(FetchDescriptor<LibraryFolder>())) ?? []
            album.displayOrder = max(
                albums.map(\.displayOrder).max() ?? -1, folders.map(\.displayOrder).max() ?? -1
            ) + 1
            album.libraryFolderID = nil
            album.libraryFolderOrder = 0
        }

        var trackNumber = 0
        for item in source.items {
            guard let copy = kept[item.oldFileId] else { continue }
            trackNumber += 1
            let track = item.track
            track.googleFileId = copy.fileId
            track.name = copy.name
            track.mimeType = item.mimeType
            track.fileSize = item.bytes
            if let modifiedTime = copy.modifiedTime { track.modifiedTime = modifiedTime }
            track.localFilePath = copy.localPath
            track.trackNumber = trackNumber
        }

        album.googleFolderId = folderId
        album.storageSource = storageSource
        album.accountId = accountId
        album.canEdit = true
        album.isFolderOwner = true
        album.cachedTracklist = tracklist
        album.trackCount = trackNumber
        fill(album)
        try? context.save()

        #if DEBUG
        print("[KeepCopy] \(album.name): kept \(trackNumber) tracks in \(storageSource.rawValue)")
        #endif
    }

    // MARK: - Helpers

    /// The library the copy landed in, on screen — as the library's own
    /// switch stores it. Written to the defaults rather than through a view,
    /// because by now the page that asked may be gone. Pages refresh what's
    /// cached once the account it brings has reached the caches.
    private static func showLibrary(_ source: StorageSource) {
        UserDefaults.standard.set(source.rawValue, forKey: AppStorageKey.viewedLibrary)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .audioCacheDidChange, object: nil)
        }
    }

    @concurrent
    private static func copyFile(_ source: URL, to destination: URL) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? fileManager.removeItem(at: destination)
        try fileManager.copyItem(at: source, to: destination)
    }

    /// A file's bytes, read off the main thread — a track can be tens of MB.
    @concurrent
    private static func contents(of url: URL) async throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }
}
