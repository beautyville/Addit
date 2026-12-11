import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers
// `PhotosPickerItem.loadTransferable` — the cover picker's presentations
// moved into this file, and the member is only visible with the module.
import PhotosUI

// AlbumDetailView's inline edit mode — subviews, lifecycle, and the
// immediate actions (delete / add / cover) whose behavior is inherited
// from the old AlbumMetadataEditorSheet. Split out of AlbumDetailView.swift
// purely for file size; same type, same access to its members.

extension AlbumDetailView {
    // MARK: - Inline edit mode

    /// Writes made *into* a cloud album — uploading an iPhone file, copying a
    /// cloud file in — always go to the album's own drive.
    ///
    /// Both remaining call sites sit in the `else` of an `album.isLocal` check
    /// (a local album writes to disk instead), so this never routes for a local
    /// album. It used to fall back to `activeService` in that case, which was
    /// unreachable dead weight that read as if local albums had a cloud
    /// destination. Where a local album genuinely needs a *source* cloud, the
    /// provider is passed explicitly — see `handleEditDriveFilesAdded`.
    private var editDriveService: any CloudDriveService { driveService }

    /// Pre-computed disc numbers keyed by TracklistItem.id, so each
    /// disc-marker row can render its label without slicing `editItems`
    /// inside the ForEach body (which interacts badly with `.onMove`
    /// diffing on UICollectionView).
    private var editDiscNumbersByItemId: [String: Int] {
        var result: [String: Int] = [:]
        var counter = 0
        for item in editItems where item.isDiscMarker {
            counter += 1
            result[item.id] = counter
        }
        return result
    }

    /// Inline replacement for `tracksSection` while editing: trash button in
    /// the number slot, tap-to-rename names, removable disc markers, and
    /// system reorder handles trailing (edit mode + `.onMove`). No section
    /// header — the add controls live in the album header where play/shuffle
    /// sit, so the first row lands at the same offset as in normal mode.
    var editTracksSection: some View {
        Section {
            ForEach(editItems) { item in
                switch item {
                case .track(let track):
                    editTrackRow(for: track)
                case .discMarker:
                    editDiscMarkerRow(for: item)
                }
            }
            .onMove { source, destination in
                withAnimation {
                    editItems.move(fromOffsets: source, toOffset: destination)
                }
            }
        }
    }

    /// Mirrors `TrackRow`'s exact geometry (24pt leading slot, two-line
    /// name + size stack, 8pt vertical padding, same row insets) so rows
    /// keep their proportions when edit mode toggles — only the leading
    /// slot's content and the trailing control change.
    @ViewBuilder
    private func editTrackRow(for track: Track) -> some View {
        let isCurrentTrack = playerService.currentTrack?.googleFileId == track.googleFileId
        HStack(spacing: 12) {
            if album.canEdit {
                Button {
                    editTrackToDelete = track
                } label: {
                    Image(systemName: "trash")
                        .font(.uiSubheadline)
                        .foregroundStyle(.red)
                        .frame(width: 24)
                }
                .buttonStyle(.plain)
            } else {
                // Styled as `TrackRow`'s number, so it doesn't change on
                // the way into edit mode.
                Text("\(editTrackNumbers[track.googleFileId] ?? 0)")
                    .font(.uiCaption)
                    .foregroundStyle(track.isHidden ? Color.secondary.opacity(0.3) : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: 24)
            }

            Button {
                beginEditRename(.track(track))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(editedTrackNames[track.googleFileId] ?? track.displayName)
                        .font(.uiBody.weight(.medium))
                        .foregroundColor(isCurrentTrack ? themeService.accentColor : track.isHidden ? Color.secondary.opacity(0.5) : .primary)
                        .fadingTruncation()

                    HStack(spacing: 4) {
                        if track.isLocal || cachedTrackIds.contains(track.googleFileId) {
                            Circle()
                                .frame(width: 6, height: 6)
                                .foregroundColor(track.isHidden ? Color.secondary.opacity(0.3) : .secondary)
                        }
                        if let size = track.fileSize {
                            Text(String(format: "%.1f MB", Double(size) / 1_048_576.0))
                                .font(.uiCaption)
                                .foregroundColor(track.isHidden ? Color.secondary.opacity(0.3) : .secondary)
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .listRowInsets(EdgeInsets(top: 3, leading: AlbumDetailView.trackRowLeadingInset, bottom: 3, trailing: AlbumDetailView.trackRowTrailingInset))
        .listRowBackground(Color.clear)
    }

    /// Track numbers for the read-only edit fallback (no delete permission).
    private var editTrackNumbers: [String: Int] {
        var numbers: [String: Int] = [:]
        var count = 0
        for item in editItems {
            if case .track(let track) = item {
                count += 1
                numbers[track.googleFileId] = count
            }
        }
        return numbers
    }

    /// Mirrors `DiscMarkerRow`'s chassis — same caption font, same
    /// flex-divider centering, same 4pt vertical padding — with the remove
    /// button sitting where the duration readout does, so disc rows keep
    /// their height and the label its position when edit mode toggles.
    @ViewBuilder
    private func editDiscMarkerRow(for item: TracklistItem) -> some View {
        HStack(spacing: 8) {
            removeDiscMarkerButton(for: item).hidden()

            VStack { Divider() }
                .opacity(0)

            Text("Disc \(editDiscNumbersByItemId[item.id] ?? 1)")
                .font(.uiCaption)
                .foregroundStyle(.secondary)

            VStack { Divider() }

            removeDiscMarkerButton(for: item)
        }
        .padding(.vertical, 4)
        .listRowInsets(EdgeInsets(top: 3, leading: AlbumDetailView.trackRowLeadingInset, bottom: 3, trailing: AlbumDetailView.trackRowTrailingInset))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func removeDiscMarkerButton(for item: TracklistItem) -> some View {
        Button {
            let targetId = item.id
            withAnimation {
                editItems.removeAll { $0.id == targetId }
            }
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.uiCaption)
                .foregroundStyle(.tertiary)
                // Same trailing offset as DiscMarkerRow's durationText, so
                // the icon's right edge lines up with the disc's time.
                .padding(.trailing, 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Every edit-mode presentation: rename popup, delete confirmation, error
    /// alert, file importer, cloud picker.
    ///
    /// Applied to the whole screen, **not** to the header's own add control
    /// (now `editAddMenu`), where these used to live. That control is inside
    /// `headerSection`, which is a row in a `List` — so scrolling it off screen
    /// tears it down and takes any alert attached to it with it, while the
    /// `@State` driving the alert stays set.
    /// That desync is invisible until you hit it and then total: renaming your
    /// way down a long tracklist scrolls the header away, and from that point
    /// tapping a name sets `editRenameTarget` to a value that is already
    /// non-nil, so `isPresented` never transitions and nothing opens. Scroll
    /// back or re-enter edit mode and the modifier reattaches, finds the
    /// binding still true, and presents whichever track was stranded there.
    ///
    /// Still one grouped function so the main body chain grows by a single
    /// call — the type-checker budget was the reason these were tucked away,
    /// and it is still a real constraint on this view.
    @ViewBuilder
    func editModePresentations(_ content: some View) -> some View {
        bulkRenamePresentations(coverPresentations(content))
            // `presenting:` hands the target to the action. Reading
            // `editRenameTarget` inside the button instead is a race: dismissal
            // clears the binding, and if that lands first the rename is
            // silently dropped.
            //
            // Our own popup rather than an `.alert` with a `TextField` in it:
            // an alert's buttons fire for a finger that merely *drags* onto
            // them, so selecting a name and sliding past the field's edge hit
            // Cancel and lost the edit. See `PromptSheet`.
            .prompt(
                editRenameAlertTitle,
                isPresented: editRenameAlertBinding,
                presenting: editRenameTarget,
                placeholder: editRenamePlaceholder,
                text: $editRenameText,
                multiline: editRenameTarget?.isMultiline ?? false
            ) { target in
                applyEditRename(to: target)
            }
            .alert("Delete Track?", isPresented: Binding(
                get: { editTrackToDelete != nil },
                set: { if !$0 { editTrackToDelete = nil } }
            )) {
                Button("Delete", role: .destructive) {
                    if let track = editTrackToDelete {
                        Task { await deleteEditTrack(track) }
                    }
                }
                Button("Cancel", role: .cancel) { editTrackToDelete = nil }
            } message: {
                Text(deleteEditTrackMessage)
            }
            .alert("Couldn't Save Changes", isPresented: Binding(
                get: { editErrorMessage != nil },
                set: { if !$0 { editErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(editErrorMessage ?? "")
            }
            .alert("Couldn't Sign In", isPresented: Binding(
                get: { editSignInError != nil },
                set: { if !$0 { editSignInError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(editSignInError ?? "")
            }
            .fileImporter(
                isPresented: $showEditDocumentPicker,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: true
            ) { result in
                Task { await handleEditPickedFiles(result) }
            }
            // The chosen cloud *is* the presentation's identity, so the picker
            // can't open without knowing which drive it's reading — the same
            // shape as "Copy from…" in the library. Either cloud, for any
            // album (`addTracks(from:)`).
            .sheet(item: $editDriveSource) { provider in
                DriveAudioPickerView(
                    targetFolderId: album.googleFolderId,
                    onFilesAdded: { files in
                        Task { await handleEditDriveFilesAdded(files, from: provider) }
                    },
                    provider: provider
                )
                .scrollIndicators(.hidden)
            }
    }

    // MARK: Bulk renaming

    /// "More", at the left end of the edit row — the slot shuffle occupies in
    /// view mode.
    ///
    /// Wears play's `GlassRim` rather than shuffle's bare glyph. The ring
    /// marks the one control on a row that does something rather than naming
    /// something, and in edit mode that is this and the add menu opposite it —
    /// shuffle's ringless treatment is about *not* competing with play, and
    /// there is no play here to lose to.
    ///
    /// Everything in it rewrites every track's name at once, which is why it
    /// isn't in the add menu: that one adds things, this one edits what is
    /// already there, and a destructive bulk action buried under a "+" is a
    /// place nobody would look for it or expect to find it.
    var editMoreMenu: some View {
        Menu {
            Button {
                removePrefixText = ""
                showRemovePrefixPrompt = true
            } label: {
                Label("Remove Prefix…", systemImage: "textformat")
            }
            Button {
                removeLeadingCount = 1
                showRemoveLeadingPrompt = true
            } label: {
                Label("Remove First Characters…", systemImage: "delete.left")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.ui(20, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(
                    width: AlbumDetailView.playControlSize,
                    height: AlbumDetailView.playControlSize
                )
                .overlay { GlassRim(shape: Circle()) }
                .contentShape(Circle())
        }
        // Nothing to rewrite, so the ring would open onto two dead rows.
        .disabled(editTracks.isEmpty)
    }

    /// Every track in the running order, markers dropped — what the bulk
    /// operations act on, and what decides whether the menu has anything to do.
    var editTracks: [Track] {
        editItems.compactMap(\.asTrack)
    }

    /// The name a track carries *in this session*: the pending rename if it
    /// has one, otherwise the name it arrived with. Extension-free, because
    /// that is what the rename popup edits and what the tracklist draws —
    /// `renameChangedEditTracks` puts the extension back on the way out.
    func editingName(for track: Track) -> String {
        editedTrackNames[track.googleFileId] ?? track.displayName
    }

    /// Stage a rewritten name, or leave the track alone.
    ///
    /// Both operations only ever *remove* characters, so the one thing they
    /// can produce that a rename can't is nothing at all. A track whose name
    /// would be emptied is skipped rather than renamed to a placeholder: the
    /// count is chosen for the album, not per track, and one short name in a
    /// hundred shouldn't be silently turned into "Untitled".
    ///
    /// The result still goes through `sanitizedFileName`, which is what stops
    /// a cut landing mid-name from leaving a leading dot — a name that starts
    /// with one is a hidden file on disk.
    private func stageBulkRename(_ candidate: String, for track: Track) {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let safe = TrackSplitEngine.sanitizedFileName(trimmed)
        guard !safe.isEmpty else { return }
        editedTrackNames[track.googleFileId] = safe
    }

    /// Drop `prefix` from the front of every track name that starts with it.
    ///
    /// Case-insensitive, because the prefix is being *removed* — matching
    /// "the " against "The Sun" is what the user meant, and making them match
    /// the album's own capitalisation is a rule with no upside. Tracks that
    /// don't start with it are untouched, so a prefix that only half the album
    /// carries does the right thing on the half that has it.
    ///
    /// The prefix is used exactly as typed, including trailing spaces: typing
    /// "01 " and typing "01" are different requests, and trimming the field
    /// would collapse them into the one that leaves a space behind.
    func removeEditPrefix(_ prefix: String, from tracks: [Track]) {
        guard !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        withAnimation {
            for track in tracks {
                let current = editingName(for: track)
                guard current.lowercased().hasPrefix(prefix.lowercased()) else { continue }
                stageBulkRename(String(current.dropFirst(prefix.count)), for: track)
            }
        }
    }

    /// Drop the first `count` characters from every track name.
    func removeEditLeadingCharacters(_ count: Int, from tracks: [Track]) {
        guard count > 0 else { return }
        withAnimation {
            for track in tracks {
                let current = editingName(for: track)
                guard current.count > count else { continue }
                stageBulkRename(String(current.dropFirst(count)), for: track)
            }
        }
    }

    /// Before and after for the first track a given count would actually
    /// change — the line under the wheel.
    ///
    /// The *first changed* track rather than the first track: on an album
    /// where track one is the short one, previewing it would show a row that
    /// doesn't move while every other name did, which reads as the control
    /// being broken.
    func removeLeadingPreview(_ count: Int) -> (before: String, after: String)? {
        for track in editTracks {
            let current = editingName(for: track)
            guard current.count > count else { continue }
            let after = String(current.dropFirst(count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !after.isEmpty else { continue }
            return (current, after)
        }
        return nil
    }

    /// Edit mode's counterpart to `playButton`, riding in the same slot on the
    /// same line: one ⊕ holding everything you can add to the album.
    ///
    /// These actions used to be a labelled row of their own under the title,
    /// keeping the 56pt band the transport occupied back when it
    /// had a row to itself. Play and shuffle moved up onto the title's line
    /// and this row didn't, so it became 61pt of header — 77pt with the
    /// stack's spacing — that view mode had no counterpart for, and the
    /// tracklist dropped by exactly that much on entering edit mode. Moving
    /// it up here is what closes the gap: both headers now hold the same
    /// three slots, and only what is drawn inside them changes.
    ///
    /// A `plus` inside `GlassRim`'s circle, worn exactly the way `play.fill`
    /// wears it — the ring marks the primary action, and adding is what edit
    /// mode is for. Plain SF Symbols on this menu's own rows: the 3D
    /// `MenuIcon` set has no disc-marker model, and half a menu of ornaments
    /// beside half a menu of flat glyphs reads worse than either on its own.
    /// The sources under "Add Tracks" are a menu of their own, and every one
    /// of them has its mark — the library selector's solid ones — so that
    /// menu wears them (2026-12-10, at the user's ask).
    var editAddMenu: some View {
        Group {
            // Never a spinner: adding runs in the background and fills the
            // toolbar's ring, so + stays usable for adding more meanwhile.
            if album.canEdit {
                Menu {
                    // "Add Tracks" opens a second menu rather than spelling
                    // every source out on the first one. There are up to three
                    // of them for a local album, and as flat rows they read as
                    // three unrelated actions that happen to share a verb —
                    // the choice is *where from*, so the verb is asked once and
                    // the sources answer it.
                    Menu {
                        Button {
                            showEditDocumentPicker = true
                        } label: {
                            MenuIcon.slabMark.label("From iPhone", fallback: "iphone")
                        }
                        // Both clouds, always — whichever one this album is
                        // kept in, and signed in or not (2026-12-10, at the
                        // user's ask). It was its own drive only for a cloud
                        // album, and only clouds with an account for a local
                        // one. A cloud without a session signs in first,
                        // staying in this library; files from the other cloud
                        // come down through the phone and go up into this one.
                        ForEach(AccountProvider.allCases) { provider in
                            Button {
                                addTracks(from: provider)
                            } label: {
                                provider.menuIcon.label("From \(provider.displayName)", fallback: "cloud")
                            }
                        }
                    } label: {
                        Label("Add Tracks", systemImage: "music.note")
                    }

                    // Everything below the rule adds something that isn't a
                    // track. Drawn only when there's something under it to
                    // separate — a disc marker needs a running order to divide,
                    // and an album that already has a blurb has nothing here.
                    if !editItems.isEmpty || editedDescriptionIsEmpty {
                        Divider()

                        if !editItems.isEmpty {
                            Button {
                                addEditDiscMarker()
                            } label: {
                                Label("Add Disc Marker", systemImage: "opticaldisc")
                            }
                            .disabled(editItems.filter(\.isDiscMarker).count >= 100)
                        }

                        // Writing the *first* blurb lives here rather than in
                        // the header, which used to hold a greyed-out
                        // "Description" for the purpose. Only when there isn't
                        // one: once the album has prose the header draws it,
                        // and tapping that is how you edit it — an "add" that
                        // means "edit" would be the second way to reach the
                        // same popup.
                        if editedDescriptionIsEmpty {
                            Button {
                                beginEditRename(.description)
                            } label: {
                                Label("Add Description", systemImage: "text.alignleft")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.ui(20, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(
                            width: AlbumDetailView.playControlSize,
                            height: AlbumDetailView.playControlSize
                        )
                        .overlay { GlassRim(shape: Circle()) }
                        .contentShape(Circle())
                }
            }
        }
    }

    /// `editMoreMenu`'s two popups.
    ///
    /// Up here rather than on the menu for the reason this whole group exists:
    /// the menu is in `headerSection`, which is a row in a `List`. Scroll it
    /// off — which a bulk rename invites, since the point is to go and look at
    /// what it did to the tracklist — and a popup attached to it goes with it
    /// while the `@State` that presents it stays true, leaving the flag stuck
    /// on and the popup unreachable.
    ///
    /// Its own function, chained rather than called, for the type-checker
    /// budget `editModePresentations` is already up against.
    ///
    /// The prefix popup takes its tracks through `presenting:`, for the race
    /// `editModePresentations` describes — dismissal clears the binding, and a
    /// rename that read the target when it fired would be dropped if that
    /// landed first. The wheel has no such parameter, so its closure reads
    /// `editTracks` directly; nothing can reorder the album while a modal
    /// popup is up over it.
    @ViewBuilder
    private func bulkRenamePresentations(_ content: some View) -> some View {
        content
            .prompt(
                "Remove Prefix",
                isPresented: $showRemovePrefixPrompt,
                presenting: editTracks,
                message: "Removes this from the start of every track name that has it.",
                placeholder: "Prefix",
                text: $removePrefixText,
                saveTitle: "Remove"
            ) { tracks in
                removeEditPrefix(removePrefixText, from: tracks)
            }
            .wheelPrompt(
                "Remove First Characters",
                isPresented: $showRemoveLeadingPrompt,
                message: "Trims this many characters off the start of every track name.",
                // 20 is past anything anyone counts by eye, and the preview
                // below the wheel is what makes a number mean something. Names
                // too short for the count are left alone rather than emptied.
                range: 1...20,
                value: $removeLeadingCount,
                preview: removeLeadingPreview
            ) { count in
                removeEditLeadingCharacters(count, from: editTracks)
            }
    }

    /// The cover picker's two presentations, and the change that feeds them.
    ///
    /// Split out of `editModePresentations` for the budget that function's own
    /// comment is about — three more modifiers on that chain tipped it past
    /// "unable to type-check this expression in reasonable time". Chained from
    /// it rather than called separately, so the body still grows by one call.
    ///
    /// Up here at all for the same reason as everything else in that function:
    /// the picker lives on the cover, the cover is in `headerSection`, and
    /// `headerSection` is a row in a `List` — scroll it away mid-edit and a
    /// crop sheet attached to it goes with it while `imageToCrop` stays set,
    /// wedging the binding exactly the way the rename popup used to wedge.
    @ViewBuilder
    private func coverPresentations(_ content: some View) -> some View {
        content
            .onChange(of: selectedCoverPhoto) { _, newValue in
                guard let newValue else { return }
                Task {
                    guard let data = try? await newValue.loadTransferable(type: Data.self),
                          let loaded = UIImage(data: data) else {
                        coverUploadErrorMessage = "The selected photo couldn't be loaded."
                        selectedCoverPhoto = nil
                        return
                    }
                    selectedCoverPhoto = nil
                    imageToCrop = CoverCropItem(image: loaded)
                }
            }
            .alert(
                "Couldn't Change Album Cover",
                isPresented: Binding(
                    get: { coverUploadErrorMessage != nil },
                    set: { if !$0 { coverUploadErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(coverUploadErrorMessage ?? "")
            }
            .fullScreenCover(item: $imageToCrop) { item in
                ImageCropperView(
                    image: item.image,
                    onCropped: { croppedImage in
                        imageToCrop = nil
                        Task { await uploadEditCroppedCover(croppedImage) }
                    },
                    onCancelled: {
                        imageToCrop = nil
                    }
                )
                .scrollIndicators(.hidden)
            }
    }

    private var deleteEditTrackMessage: String {
        let trackName = editTrackToDelete?.name ?? ""
        // Cloud deletes go to the provider's trash, not away for good — say
        // so, since that's where to look for it after a slip.
        return album.isLocal
            ? "This will delete \"\(trackName)\" from \"\(album.name)\" on this iPhone."
            : album.isOneDrive
                ? "This will move \"\(trackName)\" from \"\(album.name)\" to the OneDrive recycle bin."
                : "This will move \"\(trackName)\" from \"\(album.name)\" to the trash in Google Drive."
    }

    // MARK: Edit-mode rename popup

    private var editRenameAlertBinding: Binding<Bool> {
        Binding(
            get: { editRenameTarget != nil },
            set: { if !$0 { editRenameTarget = nil } }
        )
    }

    private var editRenameAlertTitle: String {
        switch editRenameTarget {
        case .artist: return "Edit Artist"
        case .description: return "Album Description"
        case .track: return "Rename Track"
        default: return "Rename Album"
        }
    }

    private var editRenamePlaceholder: String {
        switch editRenameTarget {
        case .artist: return "Artist"
        case .description: return "What's this album about?"
        case .track: return "Track name"
        default: return "Album title"
        }
    }

    func beginEditRename(_ target: EditRenameTarget) {
        switch target {
        case .title: editRenameText = editedTitle
        case .artist: editRenameText = editedArtist
        case .description: editRenameText = editedDescription
        case .track(let track): editRenameText = editedTrackNames[track.googleFileId] ?? track.displayName
        }
        editRenameTarget = target
    }

    /// Applies the popup's text. Empty input keeps the old title/track name
    /// (both are required); an empty artist clears the field.
    private func applyEditRename(to target: EditRenameTarget) {
        let trimmed = editRenameText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch target {
        // Title and track name both become a *file* name — the album's folder
        // and the track's file — so a typed slash is swapped for the wide one
        // here (`sanitizedFileName` covers which character and why), at the
        // one point typed text becomes a name the app keeps. Doing it
        // further down would mean doing it in three places (the local move,
        // Drive's rename, `.addit-data`) and they would disagree the first
        // time one of them was missed.
        //
        // Artist and description are not file names. The artist rides in
        // `.addit-data`'s JSON and the description is the cloud folder's own
        // `description` field; both take a slash as typed.
        case .title:
            if !trimmed.isEmpty { editedTitle = TrackSplitEngine.sanitizedFileName(trimmed) }
        case .artist:
            editedArtist = trimmed
        case .description:
            editedDescription = trimmed
        case .track(let track):
            if !trimmed.isEmpty {
                editedTrackNames[track.googleFileId] = TrackSplitEngine.sanitizedFileName(trimmed)
            }
        }
    }

    // MARK: Edit-mode lifecycle

    func enterEditMode() {
        // The single choke point for edit mode — the album's own Edit button
        // and both library context menus all arrive here, and the library ones
        // offer Edit without knowing whether the album is writable. Gating
        // anywhere else would leave one of the three paths open.
        guard album.isLocal || album.canEdit else {
            showEditAccessDenied = true
            return
        }

        editedTitle = album.name
        editedArtist = album.artistName ?? ""
        editedDescription = album.albumDescription ?? ""
        editedTrackNames = [:]
        editItems = displayItems
        editErrorMessage = nil
        // Nothing should survive from a previous session; a target left set
        // would present itself the moment the alert attaches.
        editRenameTarget = nil
        editAdditDataFileId = album.additDataFileId
        editAdditDataOwnedByMe = true
        withAnimation {
            isEditing = true
        }
        if !album.isLocal {
            Task { await resolveEditOwnership() }
        }
    }

    /// Best-effort refresh of folder ownership and the `.addit-data` file id
    /// before a save needs them (mirrors the sheet's resolve pair). Errors
    /// keep the values seeded from the album.
    private func resolveEditOwnership() async {
        if let folderMeta = try? await driveService.getFileMetadata(fileId: album.googleFolderId),
           let ownedByMe = folderMeta.ownedByMe, ownedByMe != album.isFolderOwner {
            album.isFolderOwner = ownedByMe
            try? modelContext.save()
        }
        do {
            if let item = try await driveService.findFile(named: ".addit-data", inFolder: album.googleFolderId) {
                editAdditDataFileId = item.id
                editAdditDataOwnedByMe = item.ownedByMe ?? true
            } else {
                editAdditDataFileId = nil
                editAdditDataOwnedByMe = true
            }
        } catch {
            // Keep the seeded value.
        }
    }

    func cancelEdits() {
        withAnimation { isEditing = false }
        editedTrackNames = [:]
        editRenameTarget = nil
        // Deletes, added tracks, and cover changes apply immediately —
        // rebuild the display list so they survive the cancel.
        refreshTracklist()
    }

    private func finishEditing() {
        withAnimation {
            displayItems = editItems
            isEditing = false
        }
        editedTrackNames = [:]
        editRenameTarget = nil
    }

    func saveEdits() async {
        let trimmedTitle = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        isSavingEdits = true
        defer { isSavingEdits = false }

        let trimmedArtist = editedArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let newArtist: String? = trimmedArtist.isEmpty ? nil : trimmedArtist
        let trimmedDescription = editedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let newDescription: String? = trimmedDescription.isEmpty ? nil : trimmedDescription

        if album.isLocal {
            album.name = trimmedTitle
            album.artistName = newArtist
            album.albumDescription = newDescription

            // Update track names, numbers, and persist tracklist with disc markers
            var tracklist: [String] = []
            var trackIndex = 0
            var discNumber = 0
            for item in editItems {
                switch item {
                case .track(let track):
                    if let newName = editedTrackNames[track.googleFileId], newName != track.displayName,
                       let oldURL = track.localFileURL {
                        let ext = oldURL.pathExtension
                        let newFileName = "\(newName).\(ext)"
                        let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(newFileName)
                        if oldURL != newURL {
                            try? FileManager.default.moveItem(at: oldURL, to: newURL)
                            // Store relative path
                            if let localFilePath = track.localFilePath,
                               let lastSlash = localFilePath.range(of: "/", options: .backwards) {
                                track.localFilePath = localFilePath[localFilePath.startIndex..<lastSlash.upperBound] + newFileName
                            }
                            track.name = newFileName
                        }
                    }
                    trackIndex += 1
                    track.trackNumber = trackIndex
                    tracklist.append(track.name)
                case .discMarker:
                    discNumber += 1
                    tracklist.append("\(AdditMetadata.discMarkerPrefix)Disc \(discNumber)")
                }
            }
            album.cachedTracklist = tracklist
            try? modelContext.save()
            finishEditing()
            return
        }

        // Snapshot current state for rollback
        let previousName = album.name
        let previousArtist = album.artistName
        let previousDescription = album.albumDescription
        let allTracks = editItems.compactMap(\.asTrack)
        let previousTrackNames = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.googleFileId, $0.name) })
        let previousTrackNumbers = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.googleFileId, $0.trackNumber) })

        album.name = trimmedTitle
        album.artistName = newArtist
        album.albumDescription = newDescription
        try? modelContext.save()

        do {
            // Rename the Drive folder only when the title actually changed —
            // a plain reorder shouldn't need rename permission.
            if trimmedTitle != previousName {
                _ = try await driveService.renameFile(fileId: album.googleFolderId, newName: trimmedTitle)
            }

            // Same "only when it changed" rule, for the same reason: writing
            // the folder's description needs edit permission, and a plain
            // reorder shouldn't ask for it. Empty clears the field rather than
            // leaving the old blurb stranded upstream.
            if newDescription != previousDescription {
                try await driveService.setDescription(newDescription ?? "", fileId: album.googleFolderId)
            }

            try await renameChangedEditTracks()
            try await saveEditAdditData(artist: newArtist)
            finishEditing()
        } catch {
            // Revert all local changes on failure; stay in edit mode.
            album.name = previousName
            album.artistName = previousArtist
            album.albumDescription = previousDescription
            for item in editItems {
                if case .track(let track) = item {
                    if let oldName = previousTrackNames[track.googleFileId] {
                        track.name = oldName
                    }
                    if let oldNumber = previousTrackNumbers[track.googleFileId] {
                        track.trackNumber = oldNumber
                    }
                }
            }
            try? modelContext.save()
            editErrorMessage = error.localizedDescription
        }
    }

    private func renameChangedEditTracks() async throws {
        for item in editItems {
            guard case .track(let track) = item else { continue }
            guard let editedName = editedTrackNames[track.googleFileId] else { continue }
            let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Preserve the original file extension
            let ext = (track.name as NSString).pathExtension
            let newFileName = ext.isEmpty ? trimmed : "\(trimmed).\(ext)"
            guard newFileName != track.name else { continue }

            _ = try await driveService.renameFile(fileId: track.googleFileId, newName: newFileName)
            track.name = newFileName
        }
        try? modelContext.save()
    }

    private func saveEditAdditData(artist: String?) async throws {
        // Build interleaved tracklist with disc markers
        var discNumber = 0
        let tracklist: [String] = editItems.map { item in
            switch item {
            case .track(let track):
                return track.name
            case .discMarker:
                discNumber += 1
                return "\(AdditMetadata.discMarkerPrefix)Disc \(discNumber)"
            }
        }

        let metadata = AdditMetadata(tracklist: tracklist, artist: artist)
        let data = try JSONEncoder().encode(metadata)
        let folderId = album.googleFolderId

        if let existingId = editAdditDataFileId {
            if album.isFolderOwner && !editAdditDataOwnedByMe {
                // Claim ownership: remove the file we don't own and create a new one
                try await driveService.removeFileFromFolder(fileId: existingId, folderId: folderId)
                let item = try await driveService.createFile(
                    name: ".addit-data",
                    mimeType: "application/json",
                    inFolder: folderId,
                    data: data
                )
                editAdditDataFileId = item.id
                album.additDataFileId = item.id
                editAdditDataOwnedByMe = true
                // Notify chat that history was reset due to ownership
                // change. Chat (Drive comments) is Google-only, so this
                // goes through the concrete Google client and is skipped
                // for OneDrive albums.
                if album.storageSource == .googleDrive {
                    _ = try? await cloudRouter.google.createComment(
                        fileId: item.id,
                        content: "File ownership data was changed. Previous chat history may not persist."
                    )
                }
            } else {
                try await driveService.updateFileData(fileId: existingId, data: data, mimeType: "application/json")
            }
        } else {
            let item = try await driveService.createFile(
                name: ".addit-data",
                mimeType: "application/json",
                inFolder: folderId,
                data: data
            )
            editAdditDataFileId = item.id
            album.additDataFileId = item.id
            editAdditDataOwnedByMe = true
        }

        // Assign track numbers (skip disc markers)
        var trackNumber = 1
        for item in editItems {
            if case .track(let track) = item {
                track.trackNumber = trackNumber
                trackNumber += 1
            }
        }
        // Mirror the saved ordering so the next visit renders it instantly
        // without waiting on the .addit-data download.
        album.cachedTracklist = tracklist
        try? modelContext.save()
    }

    // MARK: Edit-mode immediate actions (delete / add / cover — sheet parity)

    private func addEditDiscMarker() {
        let existingDiscCount = editItems.filter(\.isDiscMarker).count
        guard existingDiscCount < 100 else { return }

        let newMarker = TracklistItem.discMarker(id: UUID(), label: "")

        if existingDiscCount == 0 {
            editItems.insert(newMarker, at: 0)
        } else if let lastDiscIndex = editItems.lastIndex(where: \.isDiscMarker) {
            editItems.insert(newMarker, at: lastDiscIndex + 1)
        }
    }

    private func deleteEditTrack(_ track: Track) async {
        if !track.isLocal {
            do {
                try await driveService.deleteFile(fileId: track.googleFileId)
            } catch {
                // Upstream delete failed — leave everything, local copy
                // included, so the track is still playable and retryable.
                editErrorMessage = "Couldn't delete \"\(track.name)\". \(error.localizedDescription)"
                editTrackToDelete = nil
                return
            }
        }
        // Out of the player before it's out of the store — a queued reference
        // to a deleted model is a crash at the next gapless preload.
        playerService.forget(trackIds: [track.googleFileId])
        // Local file or offline copy, whichever this track has. Shared with
        // every other deletion path so none of them can drift apart.
        LibraryCleanup.purge(track, cache: cacheService)
        cachedTrackIds.remove(track.googleFileId)
        let targetId = track.googleFileId
        withAnimation {
            editItems.removeAll { $0.id == targetId }
            displayItems.removeAll { $0.id == targetId }
        }
        editedTrackNames.removeValue(forKey: targetId)
        modelContext.delete(track)
        album.trackCount = max(0, album.trackCount - 1)
        try? modelContext.save()
        editTrackToDelete = nil
    }

    private func handleEditPickedFiles(_ result: Result<[URL], Error>) async {
        guard case .success(let urls) = result, !urls.isEmpty else { return }

        if album.isLocal {
            addPickedFilesToLocalAlbum(urls)
            return
        }

        // A cloud album's files go up in the background — see
        // `TransferService+AddTracks.swift`. Everything the job needs is
        // copied out of the view first: it outlives this page, and must never
        // reach back into its state.
        let album = self.album
        let service = editDriveService
        let context = modelContext
        let pending = urls.map { url in
            let mimeType = mimeTypeForExtension(url.pathExtension)
            return TransferService.PendingTrack(
                name: url.lastPathComponent,
                bytes: Self.fileSize(of: url)
            ) { progress in
                let data = try await Self.readFile(url)
                let item = try await service.createFile(
                    name: url.lastPathComponent,
                    mimeType: mimeType,
                    inFolder: album.googleFolderId,
                    data: data,
                    onProgress: progress
                )
                return album.addUploadedTrack(item, bytes: Int64(data.count), context: context)
            }
        }
        transfers.addTracks(pending, to: album)
    }

    /// A local album's "upload" is a file copy into its folder — instant, so
    /// it stays inline rather than becoming a job with a ring nobody would
    /// see move.
    private func addPickedFilesToLocalAlbum(_ urls: [URL]) {
        for url in urls {
            guard url.startAccessingSecurityScopedResource() else { continue }
            defer { url.stopAccessingSecurityScopedResource() }

            do {
                let data = try Data(contentsOf: url)
                let fileName = url.lastPathComponent
                let albumId = album.googleFolderId.replacingOccurrences(of: "local_", with: "")
                let fm = FileManager.default
                let albumDir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("LocalAlbums", isDirectory: true)
                    .appendingPathComponent(albumId, isDirectory: true)
                try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

                let destURL = albumDir.appendingPathComponent(fileName)
                try data.write(to: destURL)

                let track = Track(
                    googleFileId: "local_\(UUID().uuidString)",
                    name: fileName,
                    album: album,
                    mimeType: mimeTypeForExtension(url.pathExtension),
                    fileSize: Int64(data.count),
                    trackNumber: editItems.compactMap(\.asTrack).count + 1,
                    localFilePath: "LocalAlbums/\(albumId)/\(fileName)"
                )
                modelContext.insert(track)
                editItems.append(.track(track))
                album.trackCount += 1
            } catch {
                editErrorMessage = "Couldn't add \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        try? modelContext.save()
    }

    /// Size on disk, for the ring's weighting. Zero if it can't be read, which
    /// only makes that file move the ring all at once.
    private static func fileSize(of url: URL) -> Int64 {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Reads a file off the main thread — one the picker handed over, or a
    /// cached download — since a big one read inline stalls every frame until
    /// it's in memory.
    private static func readFile(_ url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try Data(contentsOf: url)
        }.value
    }

    /// Opens the picker on `provider`'s files — signing in to it first when
    /// there's no session for it, without leaving this library
    /// (`CloudAuthCoordinator.connect`). A cancelled sign-in just ends here.
    private func addTracks(from provider: AccountProvider) {
        guard !authService.hasSession(provider) else {
            editDriveSource = provider
            return
        }
        Task {
            guard await authService.connect(provider) else {
                // A Google account without Drive raises its own card
                // (`DriveAccessPrompt`); anything else that went wrong is said
                // here. A cancel leaves no error, and nothing to say.
                if authService.driveAccessRequest == nil, let message = authService.signInError {
                    editSignInError = message
                }
                return
            }
            // The sign-in's own sheet is still leaving; a sheet asked for
            // while it does doesn't come up.
            try? await Task.sleep(for: .milliseconds(400))
            editDriveSource = provider
        }
    }

    /// `provider` is the cloud the files were *browsed* from — either one, for
    /// any album. Reading through `editDriveService` here would download the
    /// picked IDs from the album's drive, which may not be the one browsed.
    ///
    /// A background job like an upload, for the same reasons. From the album's
    /// own drive it's a server-side copy; from the other, a download to the
    /// phone and an upload into the album's folder, as a file from the iPhone
    /// goes up — the ring follows the upload. A local album's is the download
    /// alone. Either way a file that's been played here isn't downloaded
    /// again: it comes off the phone's cache (`bytes(of:from:cache:)`).
    /// Neither a copy nor a download reports its bytes, so those move the ring
    /// a file at a time.
    private func handleEditDriveFilesAdded(
        _ files: [DriveItem], from provider: AccountProvider
    ) async {
        let album = self.album
        let context = modelContext
        let sourceService = cloudRouter.service(for: provider.storageSource)
        let targetService = editDriveService
        let cache = cacheService
        let crossesClouds = !album.isLocal && provider.storageSource != album.storageSource

        let pending = files.map { file in
            TransferService.PendingTrack(name: file.name, bytes: crossesClouds ? file.fileSizeBytes ?? 0 : 0) { progress in
                if album.isLocal {
                    // Bring it down (or off the cache) and save it locally
                    let data = try await Self.bytes(of: file, from: sourceService, cache: cache)
                    let albumId = album.googleFolderId.replacingOccurrences(of: "local_", with: "")
                    let fm = FileManager.default
                    let albumDir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("LocalAlbums", isDirectory: true)
                        .appendingPathComponent(albumId, isDirectory: true)
                    try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

                    let destURL = albumDir.appendingPathComponent(file.name)
                    try data.write(to: destURL)

                    let track = Track(
                        googleFileId: "local_\(UUID().uuidString)",
                        name: file.name,
                        album: album,
                        mimeType: file.mimeType,
                        fileSize: Int64(data.count),
                        trackNumber: album.trackCount + 1,
                        localFilePath: "LocalAlbums/\(albumId)/\(file.name)"
                    )
                    context.insert(track)
                    album.trackCount += 1
                    try? context.save()
                    return track
                } else if crossesClouds {
                    let data = try await Self.bytes(of: file, from: sourceService, cache: cache)
                    let item = try await targetService.createFile(
                        name: file.name,
                        mimeType: file.mimeType,
                        inFolder: album.googleFolderId,
                        data: data,
                        onProgress: progress
                    )
                    return album.addUploadedTrack(item, bytes: Int64(data.count), context: context)
                } else {
                    let copiedItem = try await targetService.copyFile(
                        fileId: file.id,
                        toFolder: album.googleFolderId
                    )
                    return album.addUploadedTrack(copiedItem, bytes: file.fileSizeBytes, context: context)
                }
            }
        }
        transfers.addTracks(pending, to: album)
    }

    /// `file`'s bytes, for an add that brings it through the phone: off the
    /// phone when it's been played here (`AudioCacheService.cachedDownload`),
    /// from its drive otherwise. A cached copy that won't read is no reason to
    /// fail the add — it's downloaded instead.
    private static func bytes(
        of file: DriveItem, from service: any CloudDriveService, cache: AudioCacheService
    ) async throws -> Data {
        if let cached = cache.cachedDownload(of: file.id, expectedSize: file.fileSizeBytes),
           let data = try? await readFile(cached) {
            #if DEBUG
            print("[AddTracks] \(file.name): from the cache, \(data.count) bytes, no download")
            #endif
            return data
        }
        #if DEBUG
        print("[AddTracks] \(file.name): not on the phone, downloading")
        #endif
        return try await service.downloadFileData(fileId: file.id)
    }

    private func mimeTypeForExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/x-m4a"
        case "mp4": return "audio/mp4"
        case "aac": return "audio/aac"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "aiff", "aif": return "audio/aiff"
        case "ogg": return "audio/ogg"
        case "alac": return "audio/alac"
        default: return "audio/mpeg"
        }
    }

    func uploadEditCroppedCover(_ croppedImage: UIImage) async {
        guard !isUploadingCover else { return }

        isUploadingCover = true
        defer { isUploadingCover = false }

        if album.isLocal {
            // Save cover locally
            guard let jpegData = croppedImage.jpegData(compressionQuality: 0.9) else {
                coverUploadErrorMessage = "The selected photo couldn't be converted to a JPEG cover."
                return
            }
            let albumId = album.googleFolderId.replacingOccurrences(of: "local_", with: "")
            let localBase = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("LocalAlbums", isDirectory: true)
                .appendingPathComponent(albumId, isDirectory: true)
            try? FileManager.default.createDirectory(at: localBase, withIntermediateDirectories: true)
            let coverURL = localBase.appendingPathComponent("cover.jpg")
            try? jpegData.write(to: coverURL)
            album.localCoverPath = "LocalAlbums/\(albumId)/cover.jpg"
            albumImage = croppedImage
            // A local cover is rewritten *in place*, so nothing about the album
            // changes to tell the library its thumbnail is stale — same path,
            // same (absent) cover file id. Drop the cached sizes and bump the
            // refresh token, which is what `artworkTaskID` watches.
            albumArtService.invalidateThumbnails(atPath: coverURL.path)
            albumArtService.bumpRefreshToken(for: album.googleFolderId)
            try? modelContext.save()
            return
        }

        do {
            guard let jpegData = croppedImage.jpegData(compressionQuality: 0.9) else {
                coverUploadErrorMessage = "The selected photo couldn't be converted to a JPEG cover."
                return
            }

            // If folder owner, remove unowned cover so the new one will be owned by us
            if album.isFolderOwner {
                if let existingCover = try await driveService.findCoverImage(inFolder: album.googleFolderId),
                   existingCover.ownedByMe == false {
                    try await driveService.removeFileFromFolder(fileId: existingCover.id, folderId: album.googleFolderId)
                }
            }

            let previousCoverFileId = album.coverFileId
            let coverItem = try await driveService.upsertCoverImage(inFolder: album.googleFolderId, data: jpegData)

            albumArtService.invalidateImage(for: previousCoverFileId)
            albumArtService.invalidateImage(for: coverItem.id)

            let cachedImage = albumArtService.cacheImageData(jpegData, for: coverItem.id)
            albumImage = cachedImage ?? croppedImage

            let resolution = AlbumArtResolution(
                image: cachedImage,
                resolvedCoverItem: coverItem,
                shouldPersistMetadata: true
            )

            albumArtService.applyResolution(resolution, to: album, modelContext: modelContext)
            album.coverModifiedTime = nil
            album.coverUpdatedAt = .now
            try? modelContext.save()
            albumArtService.bumpRefreshToken(for: album.googleFolderId)
        } catch {
            coverUploadErrorMessage = error.localizedDescription
        }
    }

    /// A per-track snapshot taken on the main actor so the zip build can run
    /// entirely off it without touching SwiftData models.
    private struct ZipTrackPlan: Sendable {
        let fileId: String
        let name: String
        let localURL: URL?      // populated for local albums
        let cachedURL: URL?     // existing offline copy, for cloud albums
    }

    /// Drive names collide and can contain "/" — either would throw mid-copy
    /// and, before this, take the whole export down with it. Sanitize, then
    /// disambiguate against what's already staged.
    private static func uniqueStagingName(for name: String, existing: inout Set<String>) -> String {
        let sanitized = TrackSplitEngine.sanitizedFileName(name)
        let ns = sanitized as NSString
        let ext = ns.pathExtension
        let base = ext.isEmpty ? sanitized : ns.deletingPathExtension
        var candidate = sanitized
        var counter = 2
        while existing.contains(candidate) {
            candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            counter += 1
        }
        existing.insert(candidate)
        return candidate
    }

    func exportAlbum() async {
        guard !isExportingAlbum else { return }
        isExportingAlbum = true
        exportProgress = (0, 0, "")
        // Function-scope so every exit path clears it. This used to live
        // inside a detached Task, so a download that stalled rather than
        // threw left the flag stuck true — and from then on the guard above
        // swallowed every tap, silently, for the life of the view.
        defer { isExportingAlbum = false }

        // Snapshot everything we need off the SwiftData models up front, on
        // the main actor. The blocking file work below runs on detached tasks
        // (so playback doesn't stutter) and must not reach back into
        // Track/Album, which are main-actor-confined.
        let isLocal = album.isLocal
        let albumName = album.name
        let coverFileId = album.coverFileId
        let coverMimeType = album.coverMimeType
        let localCoverPath = album.resolvedLocalCoverPath
        let additDataFileId = album.additDataFileId
        let artistName = album.artistName
        let client = driveService
        let plans: [ZipTrackPlan] = sortedTracks.map { track in
            ZipTrackPlan(
                fileId: track.googleFileId,
                name: track.name,
                localURL: track.localFileURL,
                cachedURL: cacheService.cachedFileURL(for: track)
            )
        }
        let tracklist = album.cachedTracklist.isEmpty ? plans.map(\.name) : album.cachedTracklist
        // Encode .addit-data here (AdditMetadata's Encodable conformance is
        // main-actor-isolated) and hand the bytes to the detached writer.
        let additDataBytes: Data? = isLocal
            ? try? JSONEncoder().encode(AdditMetadata(tracklist: tracklist, artist: artistName))
            : nil

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // Sanitized on the main actor because TrackSplitEngine is MainActor-
        // isolated; the detached zip step captures the finished string.
        let safeAlbumName = TrackSplitEngine.sanitizedFileName(albumName)
        let albumDir = tempDir.appendingPathComponent(safeAlbumName)

        do {
            try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

            // A single unreadable track used to abort the entire export.
            // Stage what we can and keep a tally instead.
            var staged = 0
            var failed: [String] = []
            var usedNames: Set<String> = []

            for (index, plan) in plans.enumerated() {
                exportProgress = (current: index + 1, total: plans.count, trackName: plan.name)
                let dest = albumDir.appendingPathComponent(
                    Self.uniqueStagingName(for: plan.name, existing: &usedNames)
                )
                // A local file or an offline cache copy is reusable as-is;
                // only a cloud track with neither needs the network. Checking
                // both regardless of `isLocal` means a mis-stamped album can't
                // send us down the wrong branch.
                let source = plan.localURL ?? plan.cachedURL
                do {
                    if let source, fm.fileExists(atPath: source.path) {
                        try await Task.detached(priority: .userInitiated) {
                            let fm = FileManager.default
                            // Hardlink shares the bytes with the original;
                            // copy is the cross-volume fallback.
                            do { try fm.linkItem(at: source, to: dest) }
                            catch { try fm.copyItem(at: source, to: dest) }
                        }.value
                    } else if isLocal {
                        // Local album whose file is missing — nothing to fetch.
                        throw CocoaError(.fileNoSuchFile)
                    } else {
                        // Share-only: fetch straight into the staging folder,
                        // never touching the persistent cache.
                        try await client.downloadFile(fileId: plan.fileId, to: dest)
                    }
                    staged += 1
                } catch {
                    failed.append(plan.name)
                    #if DEBUG
                    print("[Export] Skipped \(plan.name): \(error)")
                    #endif
                }
            }

            guard staged > 0 else {
                try? fm.removeItem(at: tempDir)
                exportError = plans.isEmpty
                    ? "This album has no tracks to export."
                    : "None of the \(plans.count) tracks could be prepared. Check your connection and try again."
                return
            }

            // Cover and metadata are nice-to-have — never fail the export.
            if isLocal {
                if let localCoverPath, fm.fileExists(atPath: localCoverPath) {
                    try? fm.copyItem(atPath: localCoverPath,
                                     toPath: albumDir.appendingPathComponent("cover.jpg").path)
                }
                if let additDataBytes {
                    try? additDataBytes.write(to: albumDir.appendingPathComponent(".addit-data"))
                }
            } else {
                if let coverFileId,
                   let coverData = try? await client.downloadFileData(fileId: coverFileId) {
                    let ext: String
                    switch coverMimeType {
                    case "image/png": ext = "png"
                    case "image/gif": ext = "gif"
                    case "image/webp": ext = "webp"
                    default: ext = "jpg"
                    }
                    try? coverData.write(to: albumDir.appendingPathComponent("cover.\(ext)"))
                }
                if let additDataFileId,
                   let additData = try? await client.downloadFileData(fileId: additDataFileId) {
                    try? additData.write(to: albumDir.appendingPathComponent(".addit-data"))
                }
            }

            exportProgress = (current: plans.count, total: plans.count, trackName: "Compressing…")
            let zipURL = try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                let zipURL = tempDir.appendingPathComponent("\(safeAlbumName).zip")
                let coordinator = NSFileCoordinator()
                var coordinatorError: NSError?
                var copyError: Error?
                var resultURL: URL?
                coordinator.coordinate(readingItemAt: albumDir, options: .forUploading, error: &coordinatorError) { tempZipURL in
                    do {
                        try fm.copyItem(at: tempZipURL, to: zipURL)
                        resultURL = zipURL
                    } catch {
                        // Previously swallowed, which turned any zip-copy
                        // failure into a bare "unknown write error".
                        copyError = error
                    }
                }
                if let coordinatorError { throw coordinatorError }
                if let copyError { throw copyError }

                // Staging folder no longer needed once zipped.
                try? fm.removeItem(at: albumDir)
                guard let resultURL else { throw CocoaError(.fileWriteUnknown) }
                return resultURL
            }.value

            #if DEBUG
            if !failed.isEmpty {
                print("[Export] \(albumName): shipped \(staged)/\(plans.count), skipped \(failed)")
            }
            #endif
            shareFileURL = zipURL
        } catch {
            try? fm.removeItem(at: tempDir)
            exportError = error.localizedDescription
            #if DEBUG
            print("Failed to create album zip: \(error)")
            #endif
        }
    }

    func saveToLocalLibrary() async {
        guard !album.isLocal else { return }
        // Waits its turn, then runs. The screen is free the whole time — see
        // TransferService.
        guard let jobId = await transfers.begin(
            albumId: album.googleFolderId, albumName: album.name, kind: .saveToDevice
        ) else { return }
        defer { transfers.finish(jobId) }

        let fm = FileManager.default
        let localAlbumId = UUID().uuidString
        let albumDir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalAlbums", isDirectory: true)
            .appendingPathComponent(localAlbumId, isDirectory: true)
        try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        // Fetch all audio files from the Drive folder (handle pagination)
        var allAudioFiles: [DriveItem] = []
        var pageToken: String? = nil
        repeat {
            do {
                let response = try await driveService.listAudioFiles(inFolder: album.googleFolderId, pageToken: pageToken)
                allAudioFiles.append(contentsOf: response.files)
                pageToken = response.nextPageToken
            } catch {
                #if DEBUG
                print("[SaveToLocal] Failed to list audio files: \(error)")
                #endif
                break
            }
        } while pageToken != nil

        #if DEBUG
        print("[SaveToLocal] Found \(allAudioFiles.count) audio files in \(album.name)")
        #endif

        // Download all audio files to disk first
        struct DownloadedTrack {
            let name: String
            let mimeType: String
            let fileSize: Int64
            let relativePath: String
        }
        var downloadedTracks: [DownloadedTrack] = []

        // The listing above comes from Drive, not from our `Track` records —
        // deliberately, so files added outside the app are picked up. The
        // offline cache is keyed by `Track` though, so map back by file id to
        // find out whether we already hold these bytes.
        let tracksByFileId = Dictionary(
            album.tracks.map { ($0.googleFileId, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for (index, file) in allAudioFiles.enumerated() {
            do {
                transfers.update(jobId, current: index + 1,
                                 total: allAudioFiles.count, detail: file.name)
                let destURL = albumDir.appendingPathComponent(file.name)
                let byteCount: Int64

                if let track = tracksByFileId[file.id],
                   let cachedURL = cacheService.cachedFileURL(for: track),
                   fm.fileExists(atPath: cachedURL.path) {
                    // Already on the device: copy it. Re-downloading an album
                    // that's been made available offline is pure waste, and a
                    // file copy never loads the whole track into memory the
                    // way the download path has to.
                    try? fm.removeItem(at: destURL)
                    try fm.copyItem(at: cachedURL, to: destURL)
                    let attrs = try? fm.attributesOfItem(atPath: destURL.path)
                    byteCount = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                } else {
                    let data = try await driveService.downloadFileData(fileId: file.id)
                    try data.write(to: destURL)
                    byteCount = Int64(data.count)
                }

                guard byteCount > 0 else {
                    #if DEBUG
                    print("[SaveToLocal] Empty data for \(file.name), skipping")
                    #endif
                    try? fm.removeItem(at: destURL)
                    continue
                }

                downloadedTracks.append(DownloadedTrack(
                    name: file.name,
                    mimeType: file.mimeType,
                    fileSize: byteCount,
                    relativePath: "LocalAlbums/\(localAlbumId)/\(file.name)"
                ))
            } catch {
                #if DEBUG
                print("[SaveToLocal] Failed to download \(file.name): \(error)")
                #endif
            }
        }
        #if DEBUG
        print("[SaveToLocal] Downloaded \(downloadedTracks.count)/\(allAudioFiles.count) tracks")
        #endif

        // Fetch metadata from .addit-data
        var albumArtist: String? = album.artistName
        var tracklist: [String]? = album.cachedTracklist.isEmpty ? nil : album.cachedTracklist
        do {
            if let additDataItem = try await driveService.findFile(named: ".addit-data", inFolder: album.googleFolderId) {
                let data = try await driveService.downloadFileData(fileId: additDataItem.id)
                let metadata = try JSONDecoder().decode(AdditMetadata.self, from: data)
                if let artist = metadata.artist { albumArtist = artist }
                tracklist = metadata.tracklist
            }
        } catch {
            #if DEBUG
            print("[SaveToLocal] Failed to fetch .addit-data: \(error)")
            #endif
        }

        // Fetch cover image
        var coverRelativePath: String?
        do {
            if let coverItem = try await driveService.findCoverImage(inFolder: album.googleFolderId) {
                let coverData = try await driveService.downloadFileData(fileId: coverItem.id)
                let coverURL = albumDir.appendingPathComponent("cover.jpg")
                try coverData.write(to: coverURL)
                coverRelativePath = "LocalAlbums/\(localAlbumId)/cover.jpg"
            }
        } catch {
            #if DEBUG
            print("[SaveToLocal] Failed to fetch cover: \(error)")
            #endif
        }

        // Find the highest displayOrder across all local albums
        let localDescriptor = FetchDescriptor<Album>(
            predicate: #Predicate { $0.storageSourceRaw == "localStorage" }
        )
        let existingLocalAlbums = (try? modelContext.fetch(localDescriptor)) ?? []
        let nextOrder = (existingLocalAlbums.map(\.displayOrder).max() ?? 0) + 1

        // Insert album and tracks atomically
        let newAlbum = Album(
            googleFolderId: "local_\(localAlbumId)",
            name: album.name,
            artistName: albumArtist,
            trackCount: downloadedTracks.count,
            dateAdded: .now,
            canEdit: true,
            isFolderOwner: true,
            displayOrder: nextOrder,
            storageSource: .localStorage
        )
        newAlbum.localCoverPath = coverRelativePath
        if let tracklist, !tracklist.isEmpty {
            newAlbum.cachedTracklist = tracklist
        }
        modelContext.insert(newAlbum)

        // Determine track order from tracklist
        let orderedTrackNames: [String]? = tracklist?.filter { !$0.hasPrefix(AdditMetadata.discMarkerPrefix) }

        for (index, dl) in downloadedTracks.enumerated() {
            let trackNumber: Int
            if let orderedNames = orderedTrackNames,
               let pos = orderedNames.firstIndex(of: dl.name) {
                trackNumber = pos + 1
            } else {
                trackNumber = index + 1
            }

            let track = Track(
                googleFileId: "local_\(UUID().uuidString)",
                name: dl.name,
                album: newAlbum,
                mimeType: dl.mimeType,
                fileSize: dl.fileSize,
                trackNumber: trackNumber,
                localFilePath: dl.relativePath
            )
            modelContext.insert(track)
        }

        try? modelContext.save()
        #if DEBUG
        print("[SaveToLocal] Saved album with \(downloadedTracks.count) tracks")
        #endif

        await MainActor.run {
            // Switch to Local Library and navigate back
            storageSource = StorageSource.localStorage.rawValue
            dismiss()
        }
    }

    /// Copy this album into `provider`'s cloud, whatever it's stored on now.
    ///
    /// Was `saveToGoogleDrive`, which only ever went local → active account.
    /// Two things generalise it and nothing else changed: the destination is
    /// the *chosen* provider rather than the active one, and each file's bytes
    /// come from `fileData(for:)`, which knows where this album actually keeps
    /// them. That covers all six directions — local→either cloud, either
    /// cloud→the other, and either cloud→itself (a copy into another folder).
    func duplicateAlbum(to provider: AccountProvider, parentId: String, markStarred: Bool) async {
        guard let jobId = await transfers.begin(
            albumId: album.googleFolderId, albumName: album.name,
            kind: .duplicate(providerName: provider.displayName)
        ) else { return }
        defer { transfers.finish(jobId) }

        // The destination. Deliberately not the album-routed `driveService`
        // property (that's the *source*) and not `activeService` (the
        // destination needn't be the account you're currently looking at).
        let driveService = cloudRouter.service(for: provider.storageSource)
        // The source, for albums whose bytes live in a cloud rather than on
        // disk. `nil` for local albums, which read straight off the filesystem.
        let sourceService: (any CloudDriveService)? = album.isLocal ? nil : cloudRouter.service(for: album)

        let fm = FileManager.default
        let localTracks = sortedTracks
        let totalSteps = localTracks.count + 2 // tracks + .addit-data + cover

        do {
            // 1. Create the destination folder in Drive
            transfers.update(jobId, current: 0, total: totalSteps, detail: "Creating folder...")
            let driveFolder = try await driveService.createFolder(name: album.name, inParent: parentId)

            // Star the new folder if the user picked the Starred tab
            if markStarred {
                try? await driveService.setStarred(fileId: driveFolder.id, starred: true)
            }

            // 2. Upload .addit-data with tracklist + artist
            transfers.update(jobId, current: 1, total: totalSteps, detail: ".addit-data")
            let tracklist: [String]
            if !album.cachedTracklist.isEmpty {
                tracklist = album.cachedTracklist
            } else {
                tracklist = localTracks.map(\.name)
            }
            let metadata = AdditMetadata(tracklist: tracklist, artist: album.artistName)
            let additData = try JSONEncoder().encode(metadata)
            let additDataItem = try await driveService.createFile(
                name: ".addit-data",
                mimeType: "application/json",
                inFolder: driveFolder.id,
                data: additData
            )

            // 3. Upload cover.jpg if present — from disk for a local album,
            // otherwise pulled from the source cloud.
            var uploadedCoverItem: DriveItem?
            var coverData: Data?
            if let coverPath = album.resolvedLocalCoverPath, fm.fileExists(atPath: coverPath) {
                coverData = try? Data(contentsOf: URL(fileURLWithPath: coverPath))
            } else if let sourceService, let coverFileId = album.coverFileId {
                coverData = try? await sourceService.downloadFileData(fileId: coverFileId)
            }
            if let coverData {
                transfers.update(jobId, current: 2, total: totalSteps, detail: "cover.jpg")
                uploadedCoverItem = try? await driveService.createFile(
                    name: "cover.jpg",
                    mimeType: "image/jpeg",
                    inFolder: driveFolder.id,
                    data: coverData
                )
            }

            // 4. Upload each audio track
            struct UploadedTrack {
                let driveItem: DriveItem
                let mimeType: String
                let fileSize: Int64
                let trackNumber: Int
            }
            var uploadedTracks: [UploadedTrack] = []
            var failedTrackNames: [String] = []
            var firstUploadError: Error?

            for (index, track) in localTracks.enumerated() {
                    transfers.update(jobId, current: 2 + index + 1, total: totalSteps, detail: track.name)
                // One bad track used to abandon the whole duplicate, discarding
                // everything already uploaded and leaving a half-filled folder
                // behind at the destination. Record the failure and keep going;
                // what's missing is reported at the end.
                do {
                    // On-device copy first (the album's own file, or an offline
                    // cache of a cloud track), and only download when there isn't
                    // one — duplicating an album you've already made available
                    // offline shouldn't re-fetch every track.
                    let data: Data
                    if let url = track.localFileURL ?? cacheService.cachedFileURL(for: track),
                       fm.fileExists(atPath: url.path) {
                        data = try Data(contentsOf: url)
                    } else if let sourceService {
                        data = try await sourceService.downloadFileData(fileId: track.googleFileId)
                    } else {
                        throw DuplicateError.sourceUnavailable(track.name)
                    }
                    let mime = track.mimeType.isEmpty ? "audio/mpeg" : track.mimeType
                    let driveItem = try await driveService.createFile(
                        name: track.name,
                        mimeType: mime,
                        inFolder: driveFolder.id,
                        data: data
                    )
                    uploadedTracks.append(UploadedTrack(
                        driveItem: driveItem,
                        mimeType: mime,
                        fileSize: Int64(data.count),
                        trackNumber: track.trackNumber
                    ))
                } catch {
                    firstUploadError = firstUploadError ?? error
                    failedTrackNames.append(track.name)
                    #if DEBUG
                    print("[Duplicate] Track failed: \(track.name) — \(error)")
                    #endif
                }
            }

            #if DEBUG
            print("[Duplicate] Uploaded \(uploadedTracks.count)/\(localTracks.count) tracks")
            #endif

            // Nothing landed at all: delete the folder we just made rather than
            // leaving an orphan holding only .addit-data and a cover, and report
            // it as the outright failure it is.
            guard !uploadedTracks.isEmpty else {
                try? await driveService.deleteFile(fileId: driveFolder.id)
                throw firstUploadError ?? DuplicateError.nothingUploaded
            }

            // Keep the ordering file honest about what actually arrived — a
            // tracklist naming absent files renders as phantom rows.
            let finalTracklist = failedTrackNames.isEmpty
                ? tracklist
                : tracklist.filter { !failedTrackNames.contains($0) }
            if finalTracklist != tracklist,
               let revised = try? JSONEncoder().encode(
                   AdditMetadata(tracklist: finalTracklist, artist: album.artistName)
               ) {
                try? await driveService.updateFileData(
                    fileId: additDataItem.id, data: revised, mimeType: "application/json"
                )
            }

            // 5. Create the new Drive Album record in shared store
            let existingAlbums = (try? modelContext.fetch(FetchDescriptor<Album>())) ?? []
            let nextOrder = (existingAlbums.map(\.displayOrder).max() ?? -1) + 1

            let newAlbum = Album(
                googleFolderId: driveFolder.id,
                name: album.name,
                artistName: album.artistName,
                trackCount: uploadedTracks.count,
                dateAdded: .now,
                canEdit: true,
                isFolderOwner: true,
                displayOrder: nextOrder,
                storageSource: provider.storageSource
            )
            newAlbum.additDataFileId = additDataItem.id
            newAlbum.cachedTracklist = finalTracklist
            if let coverItem = uploadedCoverItem {
                newAlbum.coverFileId = coverItem.id
                newAlbum.coverMimeType = "image/jpeg"
                newAlbum.coverModifiedTime = coverItem.modifiedTime
                newAlbum.coverUpdatedAt = .now
            }
            // The *destination* account, which isn't necessarily the active
            // one — stamping the active email here would file the copy under
            // an account that doesn't hold it.
            if let email = authService.accountManager.activeEmail(for: provider) {
                newAlbum.accountId = AccountManager.storageIdentifier(for: email)
            }
            modelContext.insert(newAlbum)

            for uploaded in uploadedTracks {
                let track = Track(
                    googleFileId: uploaded.driveItem.id,
                    name: uploaded.driveItem.name,
                    album: newAlbum,
                    mimeType: uploaded.mimeType,
                    fileSize: uploaded.fileSize,
                    trackNumber: uploaded.trackNumber,
                    modifiedTime: uploaded.driveItem.modifiedTime
                )
                modelContext.insert(track)
            }

            try? modelContext.save()
            #if DEBUG
            print("[Duplicate] Created Drive album '\(album.name)' with \(uploadedTracks.count) tracks")
            #endif

            await MainActor.run {
                guard failedTrackNames.isEmpty else {
                    // Stay put and say what's missing. Dismissing here would
                    // tear down this view along with the alert explaining the
                    // gap, and the copy is already in the library either way.
                    saveToDriveErrorTitle = "Copied Without \(failedTrackNames.count) Track"
                        + (failedTrackNames.count == 1 ? "" : "s")
                    saveToDriveError = """
                        \(uploadedTracks.count) of \(localTracks.count) tracks copied. \
                        These didn't upload: \(Self.trackNameList(failedTrackNames))
                        """
                    return
                }
                // Switch to the library the copy landed in and navigate back.
                // This was hardcoded to Google Drive, which sent you to the
                // wrong library whenever the upload went to OneDrive.
                //
                // `selectProvider` as well as `storageSource`, and that pairing
                // is load-bearing: the viewed library and the active account
                // have to move together. Account-scoped flows — "Add Existing",
                // "Create New", the folder pickers — all browse
                // `cloudRouter.activeService`, which routes off the *account*,
                // not off which library is on screen. Setting only
                // `storageSource` left you looking at OneDrive while every
                // picker still browsed Google.
                _ = authService.selectProvider(provider)
                storageSource = provider.storageSource.rawValue
                dismiss()
            }
        } catch {
            #if DEBUG
            print("[Duplicate] Failed: \(error)")
            #endif
            await MainActor.run {
                saveToDriveErrorTitle = "Upload Failed"
                saveToDriveError = error.localizedDescription
            }
        }
    }

    /// Export a track to the iOS share sheet. The staging rules — no cache
    /// residue, hardlink an existing copy — live in `TrackExporter`, shared
    /// with the player's own share menu.
    func exportTrack(_ track: Track) {
        Task {
            do {
                shareFileURL = try await TrackExporter.stage(
                    track, driveService: driveService, cacheService: cacheService
                )
            } catch {
                #if DEBUG
                print("Failed to prepare track for sharing: \(error)")
                #endif
            }
        }
    }

    /// Joins names for an alert, capped so a wholesale failure on a 19-track
    /// album doesn't produce a wall of text.
    static func trackNameList(_ names: [String], limit: Int = 4) -> String {
        guard names.count > limit else { return names.joined(separator: ", ") }
        return "\(names.prefix(limit).joined(separator: ", ")), and \(names.count - limit) more"
    }
}

/// Failures specific to duplicating an album. `errorDescription` is what lands
/// in the alert, so these read as sentences rather than diagnostics.
enum DuplicateError: LocalizedError {
    case sourceUnavailable(String)
    case nothingUploaded

    var errorDescription: String? {
        switch self {
        case .sourceUnavailable(let name):
            return "\(name) isn't stored on this device and couldn't be downloaded."
        case .nothingUploaded:
            return "None of the tracks could be uploaded."
        }
    }
}
