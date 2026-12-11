import SwiftUI
import SwiftData

extension Notification.Name {
    /// A removed album was discarded from its page's offer, and the page has
    /// finished leaving. `object` is the album's `persistentModelID`;
    /// `LibraryView` removes it.
    static let removedAlbumDiscarded = Notification.Name("removedAlbumDiscarded")
}

/// A removed album — its folder deleted, or no longer shared with this
/// account — keeps what the phone has of it.
///
/// The sync finds the folder gone before it lists anything (`syncFromDrive`),
/// so nothing is deleted: the tracks stay listed, the downloads stay on disk,
/// and the cached cover stays up. When at least one track has a download, the
/// page offers to keep them as the user's own copy — in Google Drive, OneDrive
/// or the Local Library; for a cloud, in which account when it has more than
/// one, then in which folder, picked in "Duplicate to…"'s own picker — and
/// `TransferService.keepCopy` turns the album into that copy. Or to discard
/// the album, downloads and all.
extension AlbumDetailView {
    /// The sync found this album's folder gone. The offer comes up by itself
    /// once a visit, when there's anything on the phone to keep — so every
    /// time the album is opened, until it's kept or discarded.
    func albumFolderIsGone() {
        folderGone = true
        refreshCachedState()
        guard !hasOfferedKeepCopy, !isEditing, canKeepCopy else { return }
        hasOfferedKeepCopy = true
        Task {
            // Not while the page is still sliding in, should the folder check
            // have beaten the push: a presentation asked for mid-transition
            // can be dropped.
            try? await Task.sleep(for: .seconds(FlatSlideAnimator.duration + 0.1))
            // Nor over the alert of a copy that failed, which is up first and
            // says why; the note's button offers again after it.
            guard !isEditing, canKeepCopy, transfers.failures[album.googleFolderId] == nil else { return }
            showKeepCopyOffer = true
        }
    }

    /// Something is on the phone to keep, and a copy isn't already on its way.
    var canKeepCopy: Bool {
        !cachedTrackIds.isEmpty && !isKeepingCopy
    }

    var isKeepingCopy: Bool {
        transfers.jobs.contains { $0.albumId == album.googleFolderId && $0.kind.isKeepCopy }
    }

    /// The cloud this album was in, by name.
    private var goneFrom: String {
        album.storageSource.provider?.displayName ?? "the cloud"
    }

    /// Accounts of `provider` a copy can go in, the one in use first.
    func keepCopyAccounts(for provider: AccountProvider) -> [Account] {
        let manager = authService.accountManager
        let accounts = manager.accounts.filter { $0.provider == provider }
        return accounts.filter(manager.isInUse) + accounts.filter { !manager.isInUse($0) }
    }

    // MARK: - The note

    /// In place of the sync's error line: why the album looks the way it does,
    /// and the way back to the offer once it's been put away.
    var removedAlbumSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label(
                    "Gone from \(goneFrom): deleted, or no longer shared with you."
                        + (cachedTrackIds.isEmpty ? " None of its tracks are saved on this iPhone." : ""),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.uiCaption)
                .foregroundStyle(.secondary)

                if canKeepCopy {
                    Button("Keep Your Own Copy…") { showKeepCopyOffer = true }
                        .font(.uiCaption.weight(.semibold))
                        .buttonStyle(.borderless)
                }
            }
            .listRowSeparator(.hidden)
        }
    }

    // MARK: - The offer

    private var keepCopyMessage: String {
        let total = album.tracks.count
        let saved = album.tracks.filter { cachedTrackIds.contains($0.googleFileId) }.count
        let which: String
        if saved == total {
            which = total == 1 ? "Its one track is" : "All \(total) of its tracks are"
        } else {
            which = "\(saved) of its \(total) tracks \(saved == 1 ? "is" : "are")"
        }
        let them = saved == 1 ? "it" : "them"
        return "“\(album.name)” is gone from \(goneFrom): deleted, or no longer shared with you. "
            + "\(which) saved on this iPhone. Keep \(them) as your own copy, with the album's details, "
            + "or discard the album and delete \(them)."
    }

    // Alerts, not action sheets: the offer comes up by itself, so it sits in
    // the middle of the screen. An alert can't be tapped away, so Not Now is
    // the way to put it off — iOS stacks it last, under Discard.
    @ViewBuilder
    func keepCopyPresentations(_ content: some View) -> some View {
        content
            .alert("Keep Your Own Copy?", isPresented: $showKeepCopyOffer) {
                // Clouds with an account to put it in, then this iPhone.
                ForEach(AccountProvider.allCases) { provider in
                    if !keepCopyAccounts(for: provider).isEmpty {
                        Button("Save to \(provider.displayName)") { chooseKeepCopyCloud(provider) }
                    }
                }
                Button("Save to Local Library") { startKeepCopy(to: .local) }
                Button("Discard Album", role: .destructive) { discardRemovedAlbum() }
                Button("Not Now", role: .cancel) { }
            } message: {
                Text(keepCopyMessage)
            }
            // `presenting:` hands the cloud to the buttons; reading
            // `keepCopyProvider` in them instead races the dismissal that
            // clears it.
            .alert(
                "Which Account?",
                isPresented: Binding(
                    get: { keepCopyProvider != nil },
                    set: { if !$0 { keepCopyProvider = nil } }
                ),
                presenting: keepCopyProvider
            ) { provider in
                ForEach(keepCopyAccounts(for: provider)) { account in
                    Button(account.email) {
                        chooseKeepCopyFolder(in: provider, account: account.email)
                    }
                }
                Button("Cancel", role: .cancel) { }
            } message: { provider in
                Text("The copy goes in this account's \(provider.displayName). "
                    + "Choosing one you're not using switches to it.")
            }
            .keepCopyFolderPicker($keepCopyFolderRequest)
            // About to become the copy: stop drawing the tracks that won't
            // be in it, before they're deleted.
            .onReceive(NotificationCenter.default.publisher(for: .albumBecomingKeptCopy)) { note in
                guard note.object as? PersistentIdentifier == album.persistentModelID,
                      let leaving = note.userInfo?["leaving"] as? Set<String> else { return }
                displayItems.removeAll { item in
                    item.asTrack.map { leaving.contains($0.googleFileId) } ?? false
                }
            }
            // It became the copy: a new folder, so a page still showing it
            // shows the copy.
            .onChange(of: album.googleFolderId) {
                folderGone = false
                seedDisplayItems()
                refreshCachedState()
            }
            // Discarded, and off the screen now, so the library can take it
            // out. Any sooner, this page would still be drawing it on its way
            // out, and a deleted model traps when it's read.
            .onDisappear {
                guard discardsOnLeaving else { return }
                NotificationCenter.default.post(name: .removedAlbumDiscarded, object: album.persistentModelID)
            }
    }

    /// A cloud with one account takes the copy there; with more, which one is
    /// asked next.
    private func chooseKeepCopyCloud(_ provider: AccountProvider) {
        let accounts = keepCopyAccounts(for: provider)
        if accounts.count == 1, let only = accounts.first {
            chooseKeepCopyFolder(in: provider, account: only.email)
        } else {
            keepCopyProvider = provider
        }
    }

    /// Where in the account's cloud the copy goes, picked as "Duplicate to…"
    /// picks it. The picker browses the cloud's in-use account, so for another
    /// account the switch comes first, and the rebuilt screen asks instead of
    /// this page, which goes with the switch.
    private func chooseKeepCopyFolder(in provider: AccountProvider, account email: String) {
        // Read now, before any switch: afterwards the caches answer for the
        // other account.
        guard let source = makeKeepCopySource() else { return }
        if authService.accountManager.activeEmail(for: provider)?.lowercased() == email.lowercased() {
            keepCopyFolderRequest = KeepCopyFolderRequest(
                source: source, provider: provider, email: email, services: keepCopyServices
            )
        } else {
            transfers.switchAccount(
                thenChooseFolderFor: source, in: provider, account: email, using: keepCopyServices
            )
        }
    }

    private func startKeepCopy(to destination: KeepCopyDestination) {
        guard let source = makeKeepCopySource() else { return }
        transfers.keepCopy(source, to: destination, using: keepCopyServices)
    }

    /// Back to where the album was opened from, and the library removes it
    /// there — its own Remove from Library, downloads and cover included —
    /// once this page is gone (`onDisappear`, above).
    private func discardRemovedAlbum() {
        discardsOnLeaving = true
        dismiss()
    }

    private var keepCopyServices: KeepCopyServices {
        KeepCopyServices(
            auth: authService, router: cloudRouter, cache: cacheService,
            art: albumArtService, player: playerService, context: modelContext
        )
    }

    /// What the copy is made of, read now, while this album's account is the
    /// active one and its caches answer for it.
    ///
    /// The order is the album's own, read the way the sync reads it: the saved
    /// running order with its disc markers, then whatever that doesn't name,
    /// by track number. A disc marker comes along only if a kept track follows
    /// it before the next one.
    private func makeKeepCopySource() -> KeepCopySource? {
        enum Entry {
            case track(Track)
            case disc(String)
        }
        var remaining = sortedTracks
        var entries: [Entry] = []
        for name in album.cachedTracklist {
            if name.hasPrefix(AdditMetadata.discMarkerPrefix) {
                entries.append(.disc(name))
            } else if let index = remaining.firstIndex(where: { $0.name == name }) {
                entries.append(.track(remaining.remove(at: index)))
            }
        }
        entries += remaining.map { .track($0) }

        var taken: Set<String> = []
        var items: [KeepCopySource.Item] = []
        var tracklist: [String] = []
        var pendingDisc: String?
        for entry in entries {
            switch entry {
            case .disc(let marker):
                pendingDisc = marker
            case .track(let track):
                guard let file = cacheService.cachedFileURL(for: track) else { continue }
                let name = KeepCopySource.unique(track.name, taken: &taken)
                let onDisk = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                items.append(KeepCopySource.Item(
                    track: track, file: file, oldFileId: track.googleFileId, name: name,
                    mimeType: track.mimeType.isEmpty ? "audio/mpeg" : track.mimeType,
                    bytes: onDisk ?? track.fileSize ?? 0
                ))
                if let marker = pendingDisc {
                    tracklist.append(marker)
                    pendingDisc = nil
                }
                tracklist.append(name)
            }
        }
        guard !items.isEmpty else { return nil }

        return KeepCopySource(
            album: album, items: items, tracklist: tracklist,
            cover: albumArtService.cachedImageFileURL(for: album.coverFileId),
            oldCoverFileId: album.coverFileId,
            sourceAccountId: cacheService.activeAccountId
        )
    }
}

// MARK: - The folder

extension View {
    /// "Duplicate to…"'s folder picker, for a kept copy: picking a folder
    /// starts the copy there. Up from the album's page, or from the screen
    /// when a switch of account took the page away (`ContentView`).
    func keepCopyFolderPicker(_ request: Binding<KeepCopyFolderRequest?>) -> some View {
        modifier(KeepCopyFolderPicker(request: request))
    }
}

private struct KeepCopyFolderPicker: ViewModifier {
    @Binding var request: KeepCopyFolderRequest?
    @Environment(TransferService.self) private var transfers

    func body(content: Content) -> some View {
        content.sheet(item: $request) { pending in
            ChooseDriveFolderSheet(provider: pending.provider) { parentId, markStarred in
                request = nil
                transfers.keepCopy(
                    pending.source,
                    to: .cloud(pending.provider, email: pending.email, parentId: parentId, starred: markStarred),
                    using: pending.services
                )
            }
            .environment(pending.services.router)
            .environment(pending.services.auth)
            .scrollIndicators(.hidden)
        }
    }
}
