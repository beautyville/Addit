import SwiftUI

struct ChatView: View {
    let album: Album
    // Chat is Google-only (Drive comments API has no OneDrive
    // equivalent) — this view keeps the concrete Google client and is
    // never presented for OneDrive albums.
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(CloudAuthCoordinator.self) private var authService
    @Environment(CloudServiceRouter.self) private var cloudRouter
    @Environment(AudioPlayerService.self) private var playerService
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [DriveComment] = []
    /// The message box. Its text can carry song mentions (`@`), so it's a
    /// model rather than a string — see `ChatComposer`.
    @State private var composer: ChatComposer
    @State private var isLoading = true
    @State private var isSending = false
    @State private var error: String?
    @State private var nextPageToken: String?
    @State private var hasLoadedAll = false
    @State private var timestampDragOffset: CGFloat = 0
    @State private var timestampGeneration = 0
    @State private var members: [DrivePermission] = []
    @State private var showAccessSheet = false
    @State private var keyboardHeight: CGFloat = 0

    init(album: Album) {
        self.album = album
        _composer = State(initialValue: ChatComposer(folderId: album.googleFolderId))
    }

    private var chatFileId: String? {
        album.additDataFileId
    }

    private var showTimestamps: Bool {
        timestampDragOffset < -10
    }

    var body: some View {
        ZStack {
            if isLoading && messages.isEmpty {
                VStack {
                    Spacer()
                    LoadingIndicator(label: "Loading messages...")
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if let error {
                VStack {
                    Spacer()
                    ContentUnavailableView {
                        Label("Couldn't Load Chat", systemImage: "exclamationmark.bubble")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") {
                            self.error = nil
                            Task { await loadMessages() }
                        }
                    }
                    Spacer()
                }
            } else {
                messageList
            }

            // Fades from safe area edges into content
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color(.systemBackground), Color(.systemBackground).opacity(0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 100)
                Spacer()
                LinearGradient(
                    colors: [Color(.systemBackground), Color(.systemBackground).opacity(0)],
                    startPoint: .bottom,
                    endPoint: .top
                )
                .frame(height: 60)
            }
            .ignoresSafeArea(.keyboard)
            .allowsHitTesting(false)

            VStack {
                HStack(alignment: .center) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.uiTitle3.weight(.semibold))
                            .padding(10)
                            .glassEffect(.regular, in: Circle())
                    }

                    Spacer()

                    Button {
                        showAccessSheet = true
                    } label: {
                        chatHeader
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    // Balance the back button width
                    Color.clear
                        .frame(width: 38, height: 38)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)

                Spacer()

                VStack(spacing: 8) {
                    if !mentionTracks.isEmpty {
                        SongMentionPicker(tracks: mentionTracks) { composer.insertSong($0) }
                            .padding(.horizontal, 12)
                            .transition(.opacity.combined(with: .offset(y: 10)))
                    }
                    composerBar
                }
                .animation(.snappy(duration: 0.2), value: mentionTracks.isEmpty)
                .padding(.bottom, keyboardHeight)
            }
        }
        .ignoresSafeArea(.keyboard)
        // The header above stands in for the bar. Hidden with the per-view
        // API: `navigationBarHidden(true)` is a preference that outlives the
        // view, and the album page it was pushed from came back with no bar —
        // its back button and its ⋯ menu gone (TestFlight, build 10).
        .toolbarVisibility(.hidden, for: .navigationBar)
        .sheet(isPresented: $showAccessSheet) {
            AccessSheet(album: album)
                .environment(cloudRouter)
                .environment(authService)
                .scrollIndicators(.hidden)
        }
        .task {
            async let msgs: () = loadMessages()
            async let mbrs: () = loadMembers()
            _ = await (msgs, mbrs)
        }
        .onAppear { playerService.hideNowPlayingBar = true }
        .onDisappear { playerService.hideNowPlayingBar = false }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
            guard let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let windowScene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first
            let screenHeight = windowScene?.screen.bounds.height ?? endFrame.maxY
            let bottomInset = windowScene?.keyWindow?.safeAreaInsets.bottom ?? 0
            let newHeight = max(0, screenHeight - endFrame.origin.y - bottomInset)
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            withAnimation(.easeOut(duration: duration)) {
                keyboardHeight = newHeight
            }
        }
    }

    // MARK: - Chat Header

    private var userMembers: [DrivePermission] {
        members.filter { $0.type == "user" }
    }

    private var chatHeader: some View {
        VStack(spacing: 2) {
            if !userMembers.isEmpty {
                HStack(spacing: -6) {
                    ForEach(userMembers.prefix(3)) { member in
                        memberAvatar(member)
                    }
                    if userMembers.count > 3 {
                        Text("and \(userMembers.count - 3) more")
                            .font(.uiCaption2)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 10)
                    }
                }
            }
            Text(album.name)
                .font(.uiSubheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
    }

    @ViewBuilder
    private func memberAvatar(_ member: DrivePermission) -> some View {
        if let photoLink = member.photoLink,
           let url = URL(string: photoLink.hasPrefix("//") ? "https:\(photoLink)" : photoLink) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                memberInitials(member)
            }
            .frame(width: 24, height: 24)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 1.5))
        } else {
            memberInitials(member)
        }
    }

    private func memberInitials(_ member: DrivePermission) -> some View {
        Circle()
            .fill(Color(.systemGray4))
            .frame(width: 24, height: 24)
            .overlay {
                Text(String((member.displayName ?? member.emailAddress ?? "?").prefix(1)).uppercased())
                    .font(.ui(10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 1.5))
    }

    // MARK: - Message List

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if !hasLoadedAll && !messages.isEmpty {
                        Button("Load earlier messages") {
                            Task { await loadMoreMessages() }
                        }
                        .font(.uiCaption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                    }

                    let sorted = sortedMessages
                    let songNames = Dictionary(
                        album.tracks.map { ($0.googleFileId, $0.displayName) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    ForEach(Array(sorted.enumerated()), id: \.element.id) { index, message in
                        let isMe = message.author.me
                        let previousAuthor = index > 0 ? sorted[index - 1].author.displayName : nil
                        let nextAuthor = index < sorted.count - 1 ? sorted[index + 1].author.displayName : nil
                        let showName = !isMe && message.author.displayName != previousAuthor
                        let showAvatar = !isMe && message.author.displayName != nextAuthor
                        ChatBubble(message: message, isMe: isMe, showName: showName, showAvatar: showAvatar, showTimestamp: showTimestamps,
                                   folderId: album.googleFolderId, songNames: songNames)
                            .id(message.id)
                    }

                    // Anchor point for scrolling – sits just above the composer
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.top, 70)
                .padding(.bottom, keyboardHeight > 0 ? keyboardHeight + 60 : 60)
                .offset(x: timestampDragOffset)
            }
            .clipped()
            // A song mention's link is the song's own (`SongMention`): here it
            // goes back to the album and plays the song.
            .environment(\.openURL, OpenURLAction { url in openSong(url) })
            // Chat draws its own static top fade (above); kill the system's
            // adaptive scroll edge effect so it can't flip light/dark over it.
            .scrollEdgeEffectHidden(true, for: .top)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(
                DragGesture(minimumDistance: 30)
                    .onChanged { value in
                        let horizontal = value.translation.width
                        // Only activate on predominantly horizontal left swipes
                        guard horizontal < 0,
                              abs(horizontal) > abs(value.translation.height) else { return }
                        withAnimation(.interactiveSpring) {
                            timestampDragOffset = max(horizontal, -70)
                        }
                    }
                    .onEnded { _ in
                        timestampGeneration += 1
                        let gen = timestampGeneration
                        withAnimation(.spring(duration: 0.3)) {
                            timestampDragOffset = 0
                        }
                        Task {
                            try? await Task.sleep(for: .seconds(0.3))
                            if timestampGeneration == gen {
                                withAnimation(.easeIn(duration: 0.2)) {
                                    timestampDragOffset = 0
                                }
                            }
                        }
                    }
            )
            .onChange(of: messages.count) {
                withAnimation {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: composer.isFocused) {
                if composer.isFocused {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        withAnimation {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                }
            }
            .onAppear {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var sortedMessages: [DriveComment] {
        messages.sorted { ($0.createdDate ?? .distantPast) < ($1.createdDate ?? .distantPast) }
    }

    // MARK: - Composer

    private var hasText: Bool { composer.hasContent }

    /// The album's songs an `@` being typed could name, best first: names that
    /// start with what's typed, then names with a word that does, then the
    /// rest that contain it — each in the album's order. Empty when there's no
    /// `@` open, which is what hides the list.
    private var mentionTracks: [Track] {
        guard composer.isFocused, let query = composer.mentionQuery else { return [] }
        let tracks = album.tracks.filter { !$0.isHidden }.sorted { $0.trackNumber < $1.trackNumber }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return tracks }
        var starts: [Track] = [], words: [Track] = [], within: [Track] = []
        for track in tracks {
            let name = track.displayName
            guard let found = name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            if found.lowerBound == name.startIndex {
                starts.append(track)
            } else if !name[name.index(before: found.lowerBound)].isLetter {
                words.append(track)
            } else {
                within.append(track)
            }
        }
        return starts + words + within
    }

    private var composerBar: some View {
        HStack(spacing: 8) {
            ChatComposerField(composer: composer)
                .overlay(alignment: .leading) {
                    if composer.wireText.isEmpty {
                        Text("Message")
                            .font(.uiBody)
                            .foregroundStyle(Color(.placeholderText))
                            .allowsHitTesting(false)
                    }
                }

            if hasText {
                Button {
                    Task { await sendMessage() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.uiTitle2)
                        .foregroundStyle(.blue)
                }
                .disabled(isSending)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(.easeInOut(duration: 0.2), value: hasText)
    }

    // MARK: - Data

    private func loadMessages() async {
        guard let fileId = chatFileId else {
            error = "Chat is not available for this album yet. Open the album to sync first."
            isLoading = false
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let response = try await driveService.listComments(fileId: fileId, pageSize: 100)
            messages = response.comments
            nextPageToken = response.nextPageToken
            hasLoadedAll = response.nextPageToken == nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadMoreMessages() async {
        guard let fileId = chatFileId, let token = nextPageToken else { return }
        do {
            let response = try await driveService.listComments(fileId: fileId, pageToken: token, pageSize: 100)
            messages.insert(contentsOf: response.comments, at: 0)
            nextPageToken = response.nextPageToken
            hasLoadedAll = response.nextPageToken == nil
        } catch {
            // Silently fail on pagination
        }
    }

    private func loadMembers() async {
        do {
            members = try await driveService.listPermissions(fileId: album.googleFolderId)
        } catch {
            // Non-critical — header just won't show avatars
        }
    }

    private func sendMessage() async {
        let text = composer.wireText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let fileId = chatFileId else { return }

        composer.clear()
        isSending = true
        defer { isSending = false }

        do {
            let comment = try await driveService.createComment(fileId: fileId, content: text)
            messages.append(comment)
        } catch {
            // Restore the message on failure so user doesn't lose it
            composer.restore(text)
        }
    }

    /// A song mention, tapped: back to the album, playing the song — the
    /// album's own tap on a track (a hidden track plays on its own), and what
    /// a song link from outside does too. Anything that isn't one of this
    /// album's songs goes where it would have gone anyway.
    private func openSong(_ url: URL) -> OpenURLAction.Result {
        guard let link = AlbumShareLink(url: url),
              link.folderId == album.googleFolderId,
              let trackId = link.trackFileId,
              let track = album.tracks.first(where: { $0.googleFileId == trackId })
        else { return .systemAction }
        let queue = album.tracks.filter { !$0.isHidden }.sorted { $0.trackNumber < $1.trackNumber }
        playerService.playTrack(track, inQueue: track.isHidden ? [track] : queue)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
        return .handled
    }
}

// MARK: - Chat Bubble

private struct ChatBubble: View {
    let message: DriveComment
    let isMe: Bool
    let showName: Bool
    let showAvatar: Bool
    let showTimestamp: Bool
    /// The album's folder and its songs' names, for the songs a message names.
    let folderId: String
    let songNames: [String: String]

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if isMe { Spacer(minLength: 48) }

            if !isMe {
                if showAvatar {
                    authorAvatar
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                if showName {
                    Text(message.author.displayName)
                        .font(.uiCaption2.bold())
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                }

                content
                    .font(.uiBody)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(isMe ? Color(.systemBlue) : Color(.systemGray5),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .foregroundStyle(isMe ? .white : .primary)
            }

            if !isMe { Spacer(minLength: 48) }
        }
        .overlay(alignment: .trailing) {
            if let date = message.createdDate {
                Text(date, format: .dateTime.hour().minute())
                    .font(.uiCaption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .opacity(showTimestamp ? 1 : 0)
                    // Position just past the right edge of the bubble row
                    .offset(x: 55)
            }
        }
        .padding(.vertical, 2)
    }

    /// The message, with any songs it names drawn as chips.
    @ViewBuilder
    private var content: some View {
        let segments = SongMention.segments(in: message.content, folderId: folderId)
        if segments.contains(where: { if case .song = $0 { true } else { false } }) {
            ChatMessageText(segments: segments, songNames: songNames, isMe: isMe)
        } else {
            Text(message.content)
        }
    }

    @ViewBuilder
    private var authorAvatar: some View {
        if let photoLink = message.author.photoLink,
           let url = URL(string: photoLink.hasPrefix("//") ? "https:\(photoLink)" : photoLink) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                initialsAvatar
            }
            .frame(width: 28, height: 28)
            .clipShape(Circle())
        } else {
            initialsAvatar
        }
    }

    private var initialsAvatar: some View {
        Circle()
            .fill(Color(.systemGray4))
            .frame(width: 28, height: 28)
            .overlay {
                Text(String(message.author.displayName.prefix(1)).uppercased())
                    .font(.uiCaption2.bold())
                    .foregroundStyle(.secondary)
            }
    }
}

