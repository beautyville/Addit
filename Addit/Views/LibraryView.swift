import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers

/// A screen the library's navigation stack pushes: an album, or tracking.
/// One path for both, so an album opened from tracking sits on top of it and
/// back returns there, and both arrive with the same flat slide.
enum LibraryRoute: Hashable {
    case album(Album)
    case tracking
}

struct LibraryView: View {
    /// The enclosing NavigationStack's path (owned by ContentView) — lets
    /// library flows push an album programmatically, e.g. straight into
    /// edit mode after creating it.
    @Binding var libraryPath: [LibraryRoute]
    @Environment(\.modelContext) var modelContext
    @Environment(CloudAuthCoordinator.self) private var authService
    @Environment(CloudServiceRouter.self) private var cloudRouter
    @Environment(AudioPlayerService.self) private var playerService
    @Environment(AlbumArtService.self) var albumArtService
    @Environment(AudioCacheService.self) private var cacheService
    @Environment(FolderWatchService.self) private var folderWatch
    @Query(sort: \Album.displayOrder) var albums: [Album]
    @Query(sort: \LibraryFolder.displayOrder) var folders: [LibraryFolder]
    /// Arrange mode, folders and the drag between them — see
    /// `LibraryView+Arrange.swift`. An object rather than loose `@State` so the
    /// cards and the lifted copy can each observe just the part they draw.
    @State var arranger = LibraryArranger()
    /// The album whose delete badge was tapped, awaiting confirmation.
    @State var albumPendingRemoval: Album?
    @State var folderBeingRenamed: LibraryFolder?
    @State var folderNameDraft = ""
    @State var showFolderRename = false
    @State private var showAddAlbum = false
    /// The album Add Existing just added, to take you to once its sheet is
    /// down (`revealAddedAlbum`).
    @State private var albumToReveal: Album?
    /// The row the list scrolls to next — the list's half of the same.
    @State private var listRevealTarget: LibraryItemID?
    /// Bumped to bring every label in the grid in, as scrolling up does — so
    /// the album the grid is taking you to is named when it gets there.
    @State private var showAllLabelsRequest = 0
    @State private var showFeedback = false
    @State private var showCreateAlbum = false
    @State private var showSettings = false
    /// Set just before pushing an album so the navigation destination
    /// opens it with inline edit mode armed; cleared once that album's page
    /// is off the stack (the `onChange(of: libraryPath)` below). Replaces the
    /// old AlbumMetadataEditorSheet presentation.
    @State private var pendingEditAlbumId: String?

    /// Storage usage per account email, for the account switcher.
    ///
    /// Only ever holds the **in-use** account of each provider, and that's a
    /// limit of the providers rather than a shortcut: a drive service reports
    /// the quota of whoever it is signed in as, and `GoogleAuthService`
    /// deliberately refuses to vend a token when its current user isn't the
    /// in-use Google account. Reading a second Google account's quota would
    /// mean switching to it. Rows with no entry here simply show no bar.
    @State private var storageQuotas: [String: StorageQuota] = [:]

    /// Push the album with inline edit mode armed — used by the context
    /// menus' Edit and by flows that create an album and immediately hand
    /// it to the user for filling in (create album, import).
    func openForEditing(_ album: Album) {
        pendingEditAlbumId = album.googleFolderId
        libraryPath.append(.album(album))
    }
    @AppStorage(LibraryLayout.storageKey) var layout: LibraryLayout = .grid
    /// Which way the grid's labels go with the scroll (Developer settings).
    @AppStorage(AppStorageKey.libraryLabelEffect) var labelEffect: LibraryLabelEffect = .recall
    /// The canvas's measure of each cover, kept here so leaving the canvas
    /// and coming back doesn't measure the library again. Never read by this
    /// view's body; the canvas reads it.
    @State private var canvasTones = CoverToneCache()
    /// Add Existing's "take me to it", for the canvas, which finds the album
    /// wherever its colour put it.
    @State private var canvasReveal: CanvasReveal?
    @State private var accountToSignOut: String?
    @State private var showSignOutConfirmation = false
    @State private var showClearLocalConfirmation = false
    @State var searchText = ""
    @State var isSearchExpanded = false
    @FocusState var isSearchFocused: Bool
    /// The software keyboard is up (`dockBottomPadding`).
    @State private var isKeyboardShown = false
    /// Names the dock's glass, so the + disc's becomes the search field's.
    @Namespace private var dockGlass
    /// Live content offset of whichever list, grid or canvas is on screen,
    /// feeding the toolbar orb's spin and the brand mark's rock. Not clamped
    /// or reset between the layouts: neither ornament has a home position, so
    /// a jump just turns it.
    ///
    /// A box **this view never reads** — see `ScrollOffsetBox`. The two
    /// ornaments read it themselves, so a scroll frame invalidates them and not
    /// the whole library.
    @State private var scrollOffset = ScrollOffsetBox()
    @AppStorage(AppStorageKey.viewedLibrary) private var storageSource: String =
        StorageSource.googleDrive.rawValue
    @State private var showLocalImporter = false
    @State private var isImportingLocal = false
    @State private var importProgress: (current: Int, total: Int, trackName: String) = (0, 0, "")
    /// Which cloud "Add from…" is browsing for loose audio files. Non-nil
    /// presents the picker.
    @State private var addFromProvider: AccountProvider?
    /// Which cloud "Copy from…" is browsing. Non-nil presents the sheet — the
    /// presentation's identity *is* the chosen provider, so the sheet can't
    /// open without knowing which cloud it's reading.
    @State private var copyFromProvider: AccountProvider?

    /// The library being viewed. The stored selection IS the truth —
    /// deliberately not derived from the active account. Google Drive,
    /// OneDrive, and Local are three parallel libraries; which one you're
    /// looking at is pure UI state, and the account backing each cloud
    /// library is tracked per-provider in AccountManager.
    var currentSource: StorageSource {
        StorageSource(rawValue: storageSource) ?? .googleDrive
    }

    /// Display name of the VIEWED cloud library, for the title menu.
    var viewedCloudLabel: String {
        currentSource == .oneDrive ? "OneDrive" : "Google Drive"
    }

    /// Providers the user actually holds an account for, in a stable order.
    /// The Local library's "Add from…" and "Copy from…" offer these rather
    /// than naming whichever account happened to be active.
    private var connectedProviders: [AccountProvider] {
        let owned = Set(authService.accountManager.accounts.map(\.provider))
        return AccountProvider.allCases.filter(owned.contains)
    }

    private var libraryIsLocal: Bool { currentSource == .localStorage }

    // MARK: - Library switching
    //
    // Flipping libraries is synchronous: both providers' sessions stay
    // live in parallel, so viewing a different cloud is just a state
    // change — no auth call, no spinner. The only async case is picking a
    // cloud you have no account for, which prompts sign-in and moves only
    // if it succeeds; a cancel leaves you in the library you were already in.

    /// The three libraries side by side, left to right, and round in a ring:
    /// moving right — Google Drive to OneDrive, OneDrive to Local, Local back
    /// round to Google Drive — slides like opening an album, the new library
    /// coming in from the right; moving left slides like going back. Only the
    /// albums slide; the dock and the bar hold still (`PageSlider`).
    private static let libraryRing: [StorageSource] = [.googleDrive, .oneDrive, .localStorage]

    /// Slides the page across when the library changes (`showLibrary`).
    /// Static, not `@State`: switching to another account of a cloud rebuilds
    /// this whole screen (`AdditApp.inUseAccounts`), and the slider has to
    /// outlive that to tidy up its still (`PageSlider`).
    private static let pageSlider = PageSlider()

    /// Show `source`'s library, sliding the page across to it (`libraryRing`).
    /// For the user's own switches; the self-heal and sign-out moves just
    /// change, as nothing was asked for.
    private func showLibrary(_ source: StorageSource) {
        guard source != currentSource else { return }
        let ring = Self.libraryRing
        let from = ring.firstIndex(of: currentSource) ?? 0
        let to = ring.firstIndex(of: source) ?? 0
        Self.pageSlider.slide(forward: (to - from + ring.count) % ring.count == 1) {
            storageSource = source.rawValue
        }
    }

    private func selectCloudLibrary(_ provider: AccountProvider) {
        if authService.selectProvider(provider) {
            showLibrary(provider.storageSource)
        } else {
            // No account for that cloud yet — offer sign-in, and only move
            // once there's something to show. Moving first and retreating on
            // cancel looked equivalent but wasn't: the retreat went to Local,
            // so backing out of "OneDrive" while viewing Google Drive dumped
            // you in a third library you never asked for.
            Task {
                if await authService.addAccount(provider: provider) {
                    showLibrary(provider.storageSource)
                }
            }
        }
    }

    /// Pushes tracking, as tapping an album pushes its page — the same flat
    /// slide, the same back button. Not twice, if it's already on top.
    private func openTracking() {
        guard libraryPath.last != .tracking else { return }
        libraryPath.append(.tracking)
    }

    private func selectLocalLibrary() {
        showLibrary(.localStorage)
    }

    /// Sign into an additional cloud account and show its library.
    ///
    /// The second half is the point. Signing in is how you say which cloud
    /// you want to see, and leaving the selection alone stranded a new
    /// account behind whichever library was already up — for the case that
    /// matters most, an unfamiliar user adding their first cloud from the
    /// Local library, that meant signing into Google Drive and being shown
    /// the empty local shelf. A cancel still changes nothing.
    private func addCloudAccount(_ provider: AccountProvider) {
        Task {
            if await authService.addAccount(provider: provider) {
                showLibrary(provider.storageSource)
            }
        }
    }

    /// Switch to a specific account (from the account switcher) and show
    /// its provider's library.
    private func selectAccount(_ account: Account) {
        showLibrary(account.provider.storageSource)
        Task { await authService.switchAccount(to: account.email) }
    }

    /// One provider's accounts under a header carrying the domain they have in
    /// common — "**Google Drive**  @gmail.com" — so each row below only has to
    /// show the half that actually distinguishes it.
    @ViewBuilder
    private func accountSection(_ accounts: [Account], provider: AccountProvider) -> some View {
        let domain = sharedEmailDomain(of: accounts)
        Section {
            ForEach(accounts) { account in
                accountMenu(
                    for: account,
                    // Strips only what the header is already showing, and adds
                    // the storage line where we're able to read one.
                    subtitle: accountSubtitle(for: account, hidingDomain: domain)
                )
            }
        } header: {
            Text(sectionHeader(provider: provider, domain: domain))
        }
    }

    /// "**Google Drive**  @gmail.com" — the provider heavier than a plain bold,
    /// the domain trailing it a size down and in secondary, so it reads as an
    /// annotation rather than as part of the name.
    ///
    /// Built as an `AttributedString` because per-run *size* and *color* need
    /// real attributes; Markdown's `**` only carries weight. Be aware this is
    /// best-effort: SwiftUI hands a menu section header to UIKit, whose
    /// `UIMenu.title` is a plain `String`, so the styling may be dropped even
    /// though the text itself always survives.
    private func sectionHeader(provider: AccountProvider, domain: String?) -> AttributedString {
        var title = AttributedString(provider.displayName)
        title.font = .footnote.weight(.heavy)
        guard let domain else { return title }

        var suffix = AttributedString("  @\(domain)")
        suffix.font = .caption2
        suffix.foregroundColor = .secondary
        return title + suffix
    }

    /// The domain every one of `accounts` shares, or `nil` if they don't all
    /// share one. Two accounts differing only after the `@` — a personal and a
    /// work Google account, say — would otherwise both collapse to the same
    /// row under a header claiming a domain that fits only one of them, so in
    /// that case the rows keep their full addresses.
    private func sharedEmailDomain(of accounts: [Account]) -> String? {
        let domains = accounts.map { emailDomain($0.email) }
        guard let first = domains.first, let domain = first,
              domains.allSatisfy({ $0 == domain }) else { return nil }
        return domain
    }

    private func emailDomain(_ email: String) -> String? {
        guard let at = email.lastIndex(of: "@") else { return nil }
        let domain = email[email.index(after: at)...]
        return domain.isEmpty ? nil : String(domain)
    }

    private func emailLocalPart(_ email: String) -> String {
        guard let at = email.lastIndex(of: "@") else { return email }
        return String(email[..<at])
    }

    // MARK: - Account storage

    /// Identity of the currently in-use accounts, used as the fetch's task id
    /// so switching accounts re-reads quotas and nothing else does.
    private var inUseAccountKey: String {
        let manager = authService.accountManager
        return [manager.activeEmail(for: .google), manager.activeEmail(for: .microsoft)]
            .map { $0 ?? "-" }
            .joined(separator: "|")
    }

    private func refreshStorageQuotas() async {
        let manager = authService.accountManager
        var fetched: [String: StorageQuota] = [:]
        // Errors are swallowed on purpose: a quota is decoration on a menu, and
        // an expired token or an offline launch must not surface as an error in
        // the library. The row just renders without a bar.
        if let email = manager.activeEmail(for: .google) {
            fetched[email] = try? await cloudRouter.google.storageQuota()
        }
        if let email = manager.activeEmail(for: .microsoft) {
            fetched[email] = try? await cloudRouter.oneDrive.storageQuota()
        }
        storageQuotas = fetched
    }

    /// The account row's second line: who the account is, and — for the in-use
    /// account of each provider — how full it is.
    ///
    /// The newline is a best-effort second line. iOS renders a menu row's
    /// subtitle as a wrapping label, so it should break; if it doesn't, the
    /// string still reads correctly run together.
    private func accountSubtitle(for account: Account, hidingDomain domain: String?) -> String {
        let identity = domain == nil ? account.email : emailLocalPart(account.email)
        guard let quota = storageQuotas[account.email] else { return identity }
        return "\(identity)\n\(storageSummary(quota))"
    }

    /// How full the account is, in words.
    ///
    /// There used to be a ten-cell bar in block characters ahead of this — a
    /// menu row can't host a real progress view, so it was drawn in text. The
    /// numbers say the same thing more precisely, and the blocks read as an
    /// artefact at subtitle size.
    private func storageSummary(_ quota: StorageQuota) -> String {
        guard let limit = quota.limitBytes else {
            // Unlimited or unreported: there is no total to be a fraction of.
            return "\(usedGigabytes(quota.usedBytes)) GB used"
        }
        // "3.2 of 15 GB" — the unit belongs to the pair, so it's said once.
        return "\(usedGigabytes(quota.usedBytes)) of \(limitGigabytes(limit)) GB"
    }

    /// Bytes per gigabyte, in the **binary** sense both providers use.
    ///
    /// Google reports a "15 GB" account as 16,106,127,360 bytes — that is
    /// 15 × 2³⁰, gibibytes labelled GB — and OneDrive does the same with its
    /// 5 GB (5,368,709,120). Dividing by 10⁹, which is what
    /// `.byteCount(style: .file)` does, is arithmetically correct and reads as
    /// 16.11 and 5.37: right numbers, matching neither provider's own UI nor
    /// the figure the user is trying to reconcile it against. Dividing by 2³⁰
    /// reproduces exactly what Drive and OneDrive show.
    private static let bytesPerGigabyte = 1024.0 * 1024.0 * 1024.0

    /// Usage to a tenth of a GB. Anything that would round away to "0.0" reads
    /// "<.1" instead — a few dozen megabytes is *some* storage, and showing it
    /// as zero is the one case where rounding states something false.
    private func usedGigabytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0" }
        let gb = Double(bytes) / Self.bytesPerGigabyte
        guard gb >= 0.05 else { return "<.1" }
        return gb.formatted(.number.precision(.fractionLength(1)))
    }

    /// The limit, whole. Plan sizes are round numbers — "15", not "15.0".
    private func limitGigabytes(_ bytes: Int64) -> String {
        (Double(bytes) / Self.bytesPerGigabyte)
            .rounded()
            .formatted(.number.precision(.fractionLength(0)))
    }

    /// One row of the account switcher: name with `subtitle` as a smaller line
    /// beneath it (the second Text renders as a menu subtitle) — the local part
    /// of the address where the section header already carries the domain, the
    /// whole address where it doesn't. A checkmark marks each account that is
    /// currently *in use* (the live account for its provider) — with a Google
    /// and a Microsoft account both signed in, both show a checkmark even
    /// though only one library is viewed at a time.
    private func accountMenu(for account: Account, subtitle: String) -> some View {
        Menu {
            // "Switch to" only makes sense for accounts that are NOT in
            // use. In-use accounts (the checkmarked ones) are switched
            // between via the library menu, not here.
            if !authService.accountManager.isInUse(account) {
                Button {
                    selectAccount(account)
                } label: {
                    Label("Switch to", systemImage: "arrow.right.arrow.left")
                }
            }
            Button(role: .destructive) {
                accountToSignOut = account.email
                showSignOutConfirmation = true
            } label: {
                Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
            }
        } label: {
            // Bare Text/Text/Image in the label builder is the pattern the
            // menu bridge recognizes as title/subtitle/icon — wrapping the
            // texts in a Label swallows the subtitle.
            Text(account.name)
            Text(subtitle)
            if authService.accountManager.isInUse(account) {
                Image(systemName: "checkmark")
            }
        }
    }

    /// One gutter width everywhere: the screen-edge margins, the gaps between
    /// covers, and the gap between rows whose labels are hidden all measure
    /// `gridGutter`, and cover size is whatever fills the remainder. 12 is
    /// Cosmos's grid, measured off a screenshot of it: 12pt margins and gaps
    /// around 183pt tiles on a 402pt-wide phone, which this gives exactly.
    static let gridGutter: CGFloat = 12
    /// Above the first row and below the last, before `gridRunway`.
    private static let gridPadding: CGFloat = 16
    /// Covers never target smaller than this; wider screens add columns.
    private static let minCoverSize: CGFloat = 150

    func gridLayout(for width: CGFloat) -> (columns: [GridItem], coverSize: CGFloat) {
        let gutter = Self.gridGutter
        // A `GeometryReader` reports zero on the pass that builds it, and the
        // grid is built fresh every time this branch is entered — which is what
        // switching libraries does, since the switch passes through the empty
        // branch while the new library's albums resolve.
        //
        // The arithmetic below has no answer for that width: it clamps a
        // negative remainder to a 1pt cover. A 1pt cover asks the art service
        // for a 64px thumbnail, and 64px is what the cell then draws at 151pt
        // once the real width lands. Answer with the minimum instead, which
        // buckets to the same thumbnail size as any real phone width, so
        // nothing is laid out — or cached — from a width that isn't one.
        //
        // Nor is a width of a few points, which is what that pass reports now
        // (seen 2026-10-02: covers laid out at 2–4pt). `> 0` let it through, the
        // 64px thumbnails came back, and switching libraries — which rebuilds
        // the grid, `ContentView` being keyed on the account — brought covers
        // back blurry. Narrower than one minimum cover is not the grid's width.
        guard width >= Self.minCoverSize else {
            let column = GridItem(.fixed(Self.minCoverSize), spacing: gutter)
            return ([column, column], Self.minCoverSize)
        }
        let count = max(2, Int((width - gutter) / (Self.minCoverSize + gutter)))
        let coverSize = max(1, (width - CGFloat(count + 1) * gutter) / CGFloat(count))
        let column = GridItem(.fixed(coverSize), spacing: gutter)
        return (Array(repeating: column, count: count), coverSize)
    }

    /// Empty room after the last row: enough for the last rows to scroll up to
    /// where the rows labelled at rest sit, and they do sit there scrolled all
    /// the way down.
    ///
    /// Labels come and go with the way the grid scrolls (`LibraryLabelLine`),
    /// so a library has to scroll to name every album. Without this, one that
    /// fits on a screen couldn't, and would only ever name its top rows; and
    /// a newly added album, which lands at the end, would have nowhere near
    /// the top to be taken to. `height` is the grid's visible height, between
    /// the bars.
    private func gridRunway(height: CGFloat, line: LibraryLabelLine) -> CGFloat {
        max(0, height - (2 * Self.gridPadding + line.restingSpan))
    }

    /// Takes you to the album Add Existing just added. It lands at the end of
    /// the library, and the sheet used to close on wherever the library was —
    /// usually the top — leaving you to go and find it. Out of a search first,
    /// since what's added belongs to the whole library.
    private func revealAddedAlbum() {
        guard let album = albumToReveal else { return }
        albumToReveal = nil
        let id = LibraryItemID.album(album.persistentModelID)
        guard isSearchExpanded || !searchText.isEmpty else {
            scroll(toReveal: id)
            return
        }
        closeSearch { scroll(toReveal: id) }
    }

    /// In the grid, the item's row up to where the top row rests, with every
    /// label from the top of the screen down in — worked out from the labels
    /// (`LibraryLabelLine.scrollShowing`), not measured, since bringing them
    /// in moves every row below the screen, and the content's end with them.
    private func scroll(toReveal id: LibraryItemID) {
        if layout == .canvas {
            if case .album(let album) = id {
                canvasReveal = CanvasReveal(album: album, request: (canvasReveal?.request ?? 0) &+ 1)
            }
            return
        }
        let items = libraryArrangement().items
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if layout == .list {
            listRevealTarget = id
            return
        }
        guard let scrollView = arranger.gridScrollView else { return }
        let grid = arranger.grid
        let columns = max(grid.columns, 1)
        let line = LibraryLabelLine(cover: grid.cover, gap: grid.rowSpacing)
        // From rest, which is minus the bars' height, not zero.
        let rest = -scrollView.adjustedContentInset.top
        let end = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom
            - scrollView.bounds.height - rest
        let target = line.scrollShowing(
            row: index / columns,
            rows: (items.count + columns - 1) / columns,
            from: grid.labels,
            end: end
        )
        // The scroll is the app's, not a finger's, so it moves no labels
        // itself: they're brought in for it.
        showAllLabelsRequest &+= 1
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: rest + target), animated: true)
    }

    /// Account whose albums the viewed library shows — resolved from the
    /// VIEWED library's provider (not the global active account), so the
    /// album list is correct the instant a library flip happens.
    var activeAccountId: String? {
        guard let provider = currentSource.provider,
              let email = authService.accountManager.activeEmail(for: provider) else { return nil }
        return AccountManager.storageIdentifier(for: email)
    }

    /// A test for "belongs to the library currently on screen".
    ///
    /// Returned as a closure rather than written as a method taking an album so
    /// that `activeAccountId` — which walks the account list — is resolved once
    /// per filtering pass instead of once per album. The single definition is
    /// the point too: which albums a library contains is decided here and only
    /// here.
    ///
    /// Local Library shows every local album regardless of account; a cloud
    /// library shows only the active account's albums for that provider.
    func currentLibraryFilter() -> (Album) -> Bool {
        let source = currentSource
        let accountId = activeAccountId
        return { album in
            source == .localStorage
                ? album.storageSource == .localStorage
                : album.storageSource == source && album.accountId == accountId
        }
    }

    private var sourceAlbums: [Album] {
        albums.filter(currentLibraryFilter())
    }

    /// The account whose folders tracking follows: the viewed cloud
    /// library's. `nil` in the Local library, which has nothing to track.
    private var watchAccount: WatchAccount? {
        guard let provider = currentSource.provider,
              let email = authService.accountManager.activeEmail(for: provider) else { return nil }
        return WatchAccount(
            key: AccountManager.storageIdentifier(for: email), email: email, source: currentSource
        )
    }

    /// The viewed library's albums as tracking sees them — each one tracked
    /// automatically. Handed to tracking as a closure, so the albums are only
    /// walked when a check starts, never on a library body.
    private var watchTargets: [WatchTarget] {
        guard !libraryIsLocal else { return [] }
        return sourceAlbums.map { WatchTarget(folderId: $0.googleFolderId, name: $0.name) }
    }

    /// The library, narrowed by the search field.
    ///
    /// One pass rather than filtering `sourceAlbums`: every element of these
    /// arrays is a SwiftData model, so each test is a backing-store read with
    /// observation registration attached, and walking the store twice costs
    /// twice. Cheap now that this runs on real changes instead of on every
    /// scroll frame, but there was never a reason for it to be two passes.
    private var filteredAlbums: [Album] {
        guard !searchText.isEmpty else { return sourceAlbums }
        let query = searchText.lowercased()
        let inLibrary = currentLibraryFilter()
        return albums.filter { album in
            guard inLibrary(album) else { return false }
            return album.name.lowercased().contains(query)
                || (album.artistName?.lowercased().contains(query) ?? false)
        }
    }

    // MARK: - Dock

    /// The side discs, layout and search: the size the + button was alone,
    /// the toolbar's own button size, measured off a screenshot.
    private static let dockSideDiameter: CGFloat = 44
    /// The + disc, bigger, so the middle of the dock rises as a hump.
    private static let dockMiddleDiameter: CGFloat = 56
    /// Gap between the dock and the mini player, or the keyboard, when it's
    /// above one.
    private static let dockGap: CGFloat = 8
    /// The dock's container spacing: glass nearer than this melts together.
    private static let dockBlend: CGFloat = 16
    /// Search opening and closing: the discs' glass reshaping into the field
    /// and back. A spring of its own, not `.default`, which adds a scale and
    /// offset to glass whose content changes under the same identity.
    private static let dockMorph = Animation.spring(duration: 0.45, bounce: 0.2)

    /// Distance from the bottom safe area to the dock's bottom edge.
    ///
    /// With nothing playing the dock takes the mini player's place, its side
    /// discs centered on the line the mini play/pause button sits on —
    /// `MiniLayout`'s row center measured up from the card's bottom, plus the
    /// card's own inset off the safe area — and the + rising above them. With
    /// a track playing it stands clear above the whole pill instead. Both
    /// numbers are read from the pill rather than guessed, so a change to its
    /// geometry moves this too. With the keyboard up, it's the keyboard it
    /// stands on: the pill stays behind the keyboard (`ContentView`), and
    /// clearing it there would float the search field a card's height up.
    ///
    /// The keyboard itself, not the field's focus. Focus can outlast the
    /// keyboard — come back from an album opened off the results, or from
    /// the background — and keyed on it the dock dropped to the screen's
    /// foot with a track playing, under the mini player: no field, no ×,
    /// and no way out of search.
    private var dockBottomPadding: CGFloat {
        if isKeyboardShown {
            return Self.dockGap
        }
        if playerService.currentTrack != nil {
            return NowPlayingPill.overlayHeight + Self.dockGap
        }
        return NowPlayingPill.miniPlayCenterFromBottom - Self.dockSideDiameter / 2
    }

    /// Bottom safe area the library reserves for what floats over it, so the
    /// last row of covers rests above the furniture instead of under it.
    private var bottomOverlayInset: CGFloat {
        dockBottomPadding + Self.dockMiddleDiameter + Self.dockGap
    }

    /// Layout, add and search, left to right (2026-10-27; layout and search
    /// were in the top bar). Three discs of Liquid Glass in one container,
    /// standing closer than its spacing, so their glass melts into one shape
    /// at rest, and the bigger + in the middle rises out of it as a hump.
    /// Bottoms aligned: the hump is on top, the base runs straight.
    ///
    /// Searching, the + becomes the search field and the layout disc melts
    /// into it, while the search disc turns into the × that closes it and
    /// moves to the far right, pulling clear of the field as it goes: the
    /// same glass, matched across the change by `glassEffectID`.
    private var dock: some View {
        GlassEffectContainer(spacing: Self.dockBlend) {
            HStack(alignment: .bottom, spacing: isSearchExpanded ? Self.dockBlend + 4 : 2) {
                if isSearchExpanded {
                    searchField
                        .glassEffectID("add", in: dockGlass)
                } else {
                    layoutButton
                        .glassEffectID("layout", in: dockGlass)
                    addButton
                        .glassEffectID("add", in: dockGlass)
                }
                searchButton
                    .glassEffectID("search", in: dockGlass)
            }
            .padding(.horizontal, isSearchExpanded ? 16 : 0)
        }
    }

    /// One disc of the dock: a glyph on its own interactive glass, which is
    /// what the container melts together and what answers a press.
    private func dockDisc(_ symbol: String, diameter: CGFloat, glyph: CGFloat) -> some View {
        Image(systemName: symbol)
            // Weight stays at the default the toolbar glyphs use. A semibold
            // was once the only heavy stroke in the library and read as a
            // different icon set from the marks beside it.
            .font(.ui(glyph))
            .foregroundStyle(.primary)
            // Search into ×, and a layout's glyph into the next one's.
            .contentTransition(.symbolEffect(.replace))
            .frame(width: diameter, height: diameter)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    func openSearch() {
        withAnimation(Self.dockMorph) {
            isSearchExpanded = true
            isSearchFocused = true
        }
    }

    /// Search put away: the focus first, and a turn later the field, which
    /// morphs back into the layout and + discs. Taken out in the same
    /// transaction as the focus, the field's responder vanishes instead of
    /// resigning, and the keyboard's inset can fail to unwind — `ContentView`
    /// has that story, for the pill — and the dock rides that inset.
    func closeSearch(then completion: (() -> Void)? = nil) {
        searchText = ""
        isSearchFocused = false
        DispatchQueue.main.async {
            withAnimation(Self.dockMorph) {
                isSearchExpanded = false
            } completion: {
                completion?()
            }
        }
    }

    /// A `Menu`, so one tap opens the same tree the toolbar glyph used to.
    private var addButton: some View {
        Menu {
            addMenuContent
        } label: {
            // Sized by the ink it lays down, not by the number: a symbol's
            // point size is an em box, and a plus fills far less of one than a
            // magnifying glass does. 25 drew the same ~21pt of glyph as the
            // search glyph in a 44pt disc; it grows with its disc.
            dockDisc("plus", diameter: Self.dockMiddleDiameter, glyph: 25 * Self.dockMiddleDiameter / Self.dockSideDiameter)
        }
        .accessibilityLabel("Add album")
    }

    /// A menu the way + is: the three layouts, a tick on the one in use,
    /// whose glyph the disc wears.
    private var layoutButton: some View {
        Menu {
            Picker("Layout", selection: $layout) {
                ForEach(LibraryLayout.allCases) { option in
                    Label(option.title, systemImage: option.symbol).tag(option)
                }
            }
        } label: {
            dockDisc(layout.symbol, diameter: Self.dockSideDiameter, glyph: 20)
        }
        .accessibilityLabel("Layout")
    }

    /// Search, and once it's open the × that closes it, on the far right.
    private var searchButton: some View {
        Button {
            if isSearchExpanded { closeSearch() } else { openSearch() }
        } label: {
            dockDisc(isSearchExpanded ? "xmark" : "magnifyingglass", diameter: Self.dockSideDiameter, glyph: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSearchExpanded ? "Close Search" : "Search")
    }

    /// One tree for a cloud library, another for Local. Kept out of the button
    /// so the button can move without dragging seventy lines of menu with it.
    @ViewBuilder
    private var addMenuContent: some View {
        if currentSource.isCloud {
            Button {
                showAddAlbum = true
            } label: {
                Label("Add Existing", systemImage: "folder.badge.plus")
            }
            Button {
                showCreateAlbum = true
            } label: {
                Label("Create New", systemImage: "plus.rectangle.on.folder")
            }
        } else {
            Menu {
                Button {
                    // Create empty local album
                    createEmptyLocalAlbum()
                } label: {
                    Label("Create Empty", systemImage: "rectangle.badge.plus")
                }
                // Every source in one submenu, for the same reason as
                // "Copy from…": the cloud entry used to be whichever account
                // was active, leaving the other one unreachable.
                Menu {
                    ForEach(connectedProviders) { provider in
                        Button {
                            addFromProvider = provider
                        } label: {
                            Text(provider.displayName)
                        }
                    }
                    Button {
                        showLocalImporter = true
                    } label: {
                        Text("iPhone")
                    }
                } label: {
                    Label("Add Songs from…", systemImage: "square.and.arrow.down")
                }
            } label: {
                Label("Create New", systemImage: "plus.rectangle.on.folder")
            }
            // A submenu, not a button: this used to copy from whichever cloud
            // you happened to be in last, with no way to reach the other one.
            // Hidden entirely with no accounts — someone using the app without
            // signing in has no cloud to copy from, and an empty submenu reads
            // as broken.
            if !connectedProviders.isEmpty {
                Menu {
                    ForEach(connectedProviders) { provider in
                        Button {
                            copyFromProvider = provider
                        } label: {
                            Text(provider.displayName)
                        }
                    }
                } label: {
                    Label("Copy Albums from…", systemImage: "folder.badge.plus")
                }
            }
        }
    }

    /// The search field, in the dock where the layout and + discs were: a
    /// capsule of Liquid Glass with nothing behind it, the covers scrolling on
    /// under it. It sat under the top bar until 2026-10-27, and before that
    /// was a grey field on a band of background of its own.
    ///
    /// One field, outside the content's branches — never inside them. It
    /// used to be repeated in three of them, so typing a character that
    /// matched nothing flipped the body to the no-results branch, destroyed
    /// that `TextField` and built a different one: focus died with it and the
    /// keyboard dropped mid-word.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search albums", text: $searchText)
                .focused($isSearchFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: Self.dockSideDiameter)
        // The whole capsule is the field: interactive glass answers a press
        // anywhere on it, so a press beside the text should focus it too.
        .contentShape(.capsule)
        .onTapGesture { isSearchFocused = true }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    var body: some View {
        // Once per body: what's in this library and where. Everything below —
        // grid, list, open folder, the empty state — reads this one answer.
        let arrangement = libraryArrangement()
        let searchResults = searchText.isEmpty ? [] : filteredAlbums
        VStack(spacing: 0) {
            if !searchText.isEmpty && searchResults.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if arrangement.items.isEmpty {
                ScrollView {
                    ContentUnavailableView(
                        "No Albums Yet",
                        systemImage: "music.note.list",
                        description: Text(currentSource.isCloud
                            ? "Tap + to add folders from \(viewedCloudLabel)"
                            : "Tap + to import audio from your iPhone")
                    )
                    .padding(.top, 100)
                    .slideArrival(Self.pageSlider, key: currentSource)
                }
            } else if layout == .canvas && !arranger.isArranging {
                // Every album, folders or not, sorted by colour on a field
                // that pans every way. Arranging is the grid's, from here as
                // from the list.
                LibraryCanvas(
                    albums: searchText.isEmpty ? filteredAlbums : searchResults,
                    tones: canvasTones,
                    measure: { await coverTones(for: $0) },
                    offset: scrollOffset,
                    reveal: canvasReveal
                ) { album, size in
                    canvasCell(album, coverSize: size)
                        .slideArrival(Self.pageSlider, key: currentSource)
                }
            } else if layout == .list && !arranger.isArranging {
                // Arranging is always the grid, list layout or not: dragging
                // covers onto each other to make folders is a grid idea, and
                // the Home Screen it imitates has no list to do it in.
                ScrollViewReader { proxy in
                    List {
                        if !searchText.isEmpty {
                            ForEach(searchResults) { album in
                                albumRow(album).slideArrival(Self.pageSlider, key: currentSource)
                            }
                        } else {
                            ForEach(arrangement.items) { item in
                                switch item {
                                case .album(let album):
                                    albumRow(album)
                                        .slideArrival(Self.pageSlider, key: currentSource)
                                case .folder(let folder):
                                    folderRow(folder, albums: arrangement.contents[folder.folderID] ?? [])
                                        .slideArrival(Self.pageSlider, key: currentSource)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    // Another library arrives at its top, like a page you've
                    // just opened (`showLibrary`), and so does each search's
                    // matches, from the first (`GridIdentity.query`).
                    .id(ListIdentity(library: currentSource, query: searchText))
                    .tracksScrollOffset(into: scrollOffset)
                    .gesture(listHoldGesture())
                    // A list row's height doesn't change with the scroll, so
                    // SwiftUI's own scroll lands true here; the grid's rows
                    // do (`scroll(toReveal:)`).
                    .onChange(of: listRevealTarget) { _, target in
                        guard let target else { return }
                        listRevealTarget = nil
                        withAnimation { proxy.scrollTo(target, anchor: .center) }
                    }
                }
            } else {
                GeometryReader { geo in
                    let layout = gridLayout(for: geo.size.width)
                    let columns = layout.columns.count
                    let line = LibraryLabelLine(cover: layout.coverSize, gap: Self.gridGutter)
                    let searching = !searchText.isEmpty
                    let rows = ((searching ? searchResults.count : arrangement.items.count) + columns - 1) / columns
                    ScrollView {
                        VStack(spacing: 0) {
                            // Rows of covers a gutter apart, a row's label
                            // opening the gap under it as the scroll brings it
                            // in and closing it as the scroll takes it away
                            // (`LibraryLabelLine`), which is why each card is
                            // told its row.
                            LazyVGrid(columns: layout.columns, spacing: Self.gridGutter) {
                                if searching {
                                    // Search looks through folders: a match is
                                    // a match wherever it happens to be filed.
                                    ForEach(searchResults.enumerated(), id: \.element.id) { index, album in
                                        albumCell(album, coverSize: layout.coverSize, row: index / columns)
                                    }
                                } else {
                                    ForEach(arrangement.items.enumerated(), id: \.element.id) { index, item in
                                        switch item {
                                        case .album(let album):
                                            albumCell(album, coverSize: layout.coverSize, row: index / columns)
                                        case .folder(let folder):
                                            folderCell(
                                                folder,
                                                albums: arrangement.contents[folder.folderID] ?? [],
                                                coverSize: layout.coverSize,
                                                row: index / columns
                                            )
                                        }
                                    }
                                }
                            }
                            .onGeometryChange(for: CGPoint.self) { proxy in
                                proxy.frame(in: LibraryArranger.coordinateSpace).origin
                            } action: { origin in
                                arranger.grid.origin = origin
                            }
                            .padding(.horizontal, Self.gridGutter)
                            .padding(.top, Self.gridPadding)
                            .padding(.bottom, Self.gridPadding + gridRunway(height: geo.size.height, line: line))
                        }
                        // At least a screen tall, so the whole empty stretch
                        // under a short library is somewhere to tap "done".
                        .frame(minHeight: geo.size.height, alignment: .top)
                        // Inside the scroll view, so the slide knows which one
                        // is the new library's (`PageSlider`).
                        .slideArrival(Self.pageSlider, key: currentSource)
                        .background {
                            // Tapping away from every card ends arranging, as
                            // tapping the wallpaper does on the Home Screen.
                            // Behind the cards, so it only gets the taps
                            // they don't.
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { endArranging() }
                                .allowsHitTesting(arranger.isArranging)
                        }
                        .background(alignment: .topLeading) {
                            EnclosingScrollViewReader { arranger.gridScrollView = $0 }
                                .frame(width: 1, height: 1)
                        }
                    }
                    // Which also feeds the ornaments' offset, in place of
                    // `tracksScrollOffset`: a label growing on a row above the
                    // visible ones moves the scroll, and that mustn't turn them.
                    .revealsLibraryLabels(
                        line, effect: labelEffect, rows: rows, inset: Self.gridPadding,
                        showingAllOn: showAllLabelsRequest,
                        scrollView: { arranger.gridScrollView }, offset: scrollOffset
                    ) { labels in
                        arranger.grid.labels = labels
                    }
                    // A new effect starts on a new grid, at the top: the label
                    // state it replaces described rows above the screen, and a
                    // lazy grid can't take those changing under it. So does
                    // another library, for that reason and because it arrives
                    // like a page you've just opened (`showLibrary`). And so
                    // does every search (`GridIdentity.query`).
                    .id(GridIdentity(effect: labelEffect, library: currentSource, query: searchText))
                    // Belt to the recognizer's braces: it already refuses to
                    // share the touch with the scroll, but nothing should be
                    // able to scroll the grid out from under a card in hand.
                    .scrollDisabled(arranger.draggedItem != nil)
                    .gesture(holdGesture(
                        for: .grid,
                        count: searching ? searchResults.count : arrangement.items.count
                    ))
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: LibraryArranger.coordinateSpace)
                    } action: { frame in
                        arranger.gridViewport = frame
                    }
                    .onChange(of: layout.coverSize, initial: true) {
                        arranger.grid.columns = layout.columns.count
                        arranger.grid.cover = layout.coverSize
                        arranger.grid.columnSpacing = Self.gridGutter
                        arranger.grid.rowSpacing = Self.gridGutter
                    }
                }
            }
        }
        .appBackground()
        .statusBarBlur()
        .pageSlider(Self.pageSlider)
        .navigationTitle(arranger.isArranging ? "Arrange Library" : "")
        .onAppear {
            // Self-heal: a cloud library whose provider has no account
            // (e.g. its last account was signed out) can't render — fall
            // back to a library that can.
            if let provider = currentSource.provider,
               authService.accountManager.activeEmail(for: provider) == nil {
                if let active = authService.activeAccount {
                    storageSource = active.provider.storageSource.rawValue
                } else {
                    storageSource = StorageSource.localStorage.rawValue
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // An open folder takes the screen, as on the Home Screen: the bar
            // keeps only what arranging needs. Keyed on the folder being up,
            // not on its expansion: the bar is slow to change — the better
            // part of a frame budget several times over — so it changes as
            // the folder is put up and after it's taken down, the two moments
            // nothing is moving. Changed on the spring's first frame, it
            // stalled the folder there, both ways. `isLibraryBarCleared` is
            // that moment with a fade attached, so the items go and come back
            // rather than blinking.
            if !arranger.isArranging && !arranger.isLibraryBarCleared {
                ToolbarItem(placement: .principal) {
                    Menu {
                        Button {
                            selectCloudLibrary(.google)
                        } label: {
                            if currentSource == .googleDrive {
                                Label("Google Drive", systemImage: "checkmark")
                            } else {
                                Text("Google Drive")
                            }
                        }
                        Button {
                            selectCloudLibrary(.microsoft)
                        } label: {
                            if currentSource == .oneDrive {
                                Label("OneDrive", systemImage: "checkmark")
                            } else {
                                Text("OneDrive")
                            }
                        }
                        Button {
                            selectLocalLibrary()
                        } label: {
                            if libraryIsLocal {
                                Label("Local Library", systemImage: "checkmark")
                            } else {
                                Text("Local Library")
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            StorageSourceLogo(source: currentSource, offset: scrollOffset)
                            Image(systemName: "chevron.down")
                                .font(.uiCaption.weight(.semibold))
                        }
                        .foregroundStyle(.primary)
                        .fixedSize()
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
            } else if !arranger.isArranging {
                // Something, however empty, so the bar stays up. With nothing
                // in it the bar goes, the library moves up a bar's height
                // under the folder, and the tile the folder closes back into
                // is no longer where it opened from.
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 1, height: 1)
                }
            }
        }
        .navigationDestination(for: LibraryRoute.self) { route in
            switch route {
            case .album(let album):
                AlbumDetailView(
                    album: album,
                    startInEditMode: album.googleFolderId == pendingEditAlbumId
                )
            case .tracking:
                // Pushed like an album, with the same slide and back button.
                // An album opened from it goes on top, so back returns here.
                FolderWatchPanel(library: { watchTargets }) { album in
                    libraryPath.append(.album(album))
                }
                .appBackground()
                .statusBarBlur()
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        // Disarms a pending edit push once that album's page is off the
        // stack, so a later plain tap on the same album opens it normally.
        // It used to disarm whenever the library appeared, which stands in
        // for "popped back" but isn't it: anything that disarmed between the
        // arm and the page being built opened the new album in view mode,
        // and Create New's pushes once did (2026-12-10, not reproduced since).
        // The path is what actually says the page has gone.
        .onChange(of: libraryPath) { _, path in
            guard let id = pendingEditAlbumId, !path.contains(where: { route in
                guard case .album(let album) = route else { return false }
                return album.googleFolderId == id
            }) else { return }
            pendingEditAlbumId = nil
        }
        .toolbar {
            if arranger.isArranging {
                ToolbarItem(placement: .topBarLeading) {
                    // Right after a sort, Undo Sort leads the menu — for the
                    // grid that was sorted, the library or one folder.
                    let canUndo = arranger.sortUndo.map { $0.folderID == arranger.openFolderID } ?? false
                    // One ellipsis for what arranging can do to the grid in
                    // view: sort it (colour since 2026-10-28; artist and
                    // title A–Z since 2026-11-17), and in a folder, disband it.
                    Menu {
                        if canUndo {
                            Button {
                                undoSort()
                            } label: {
                                Label("Undo Sort", systemImage: "arrow.uturn.backward")
                            }
                        }
                        Section {
                            Button {
                                sort(by: .color)
                            } label: {
                                Label("Sort by Color", systemImage: "paintpalette")
                            }
                            Button {
                                sort(by: .artist)
                            } label: {
                                Label("Sort by Artist", systemImage: "person")
                            }
                            Button {
                                sort(by: .title)
                            } label: {
                                Label("Sort by Title", systemImage: "textformat")
                            }
                        }
                        if arranger.openFolderID != nil {
                            Button {
                                disbandOpenFolder()
                            } label: {
                                Label("Disband Folder", systemImage: "rectangle.3.group")
                            }
                        }
                    } label: {
                        // The glyph keeps its place while the spinner shows,
                        // so the glass capsule doesn't jump.
                        Image(systemName: "ellipsis")
                            .opacity(arranger.isSortingByColor ? 0 : 1)
                            .overlay {
                                if arranger.isSortingByColor { ProgressView() }
                            }
                    }
                    .disabled(arranger.isSortingByColor)
                    .accessibilityLabel("Arrange Options")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { endArranging() }
                }
            } else if !arranger.isLibraryBarCleared {
                // Background work — an album's offline download, or a transfer
                // — keeps its ring here once you leave the album that started
                // it. Before this the progress still existed on the services;
                // it just had nowhere to draw, so leaving the page made a
                // running download look like a stalled one.
                ToolbarItem(placement: .primaryAction) {
                    ActivityRing()
                }
                // Folder tracking. Not in the Local library: tracking follows
                // a cloud account, and there's none here. Search moved down
                // to the dock (`dock`) on 2026-10-27.
                if !libraryIsLocal {
                    ToolbarItem(placement: .primaryAction) {
                        FolderWatchButton(offset: scrollOffset) { openTracking() }
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        // Accounts grouped per provider under a bold service
                        // header ("Google Drive" / "OneDrive"), so same-name
                        // accounts stay distinguishable without a suffix.
                        let accounts = authService.accountManager.accounts
                        let googleAccounts = accounts.filter { $0.provider == .google }
                        let microsoftAccounts = accounts.filter { $0.provider == .microsoft }
                        if !googleAccounts.isEmpty {
                            accountSection(googleAccounts, provider: .google)
                        }
                        if !microsoftAccounts.isEmpty {
                            accountSection(microsoftAccounts, provider: .microsoft)
                        }

                        Section {
                            Menu {
                                // Both go through `addCloudAccount`, which
                                // takes you to the library you just signed
                                // into. Adding an account from the Local
                                // library used to leave you sitting in it.
                                Button {
                                    addCloudAccount(.google)
                                } label: {
                                    Label("Google Account", systemImage: "person.crop.circle")
                                }
                                Button {
                                    addCloudAccount(.microsoft)
                                } label: {
                                    Label("Microsoft Account", systemImage: "cloud")
                                }
                            } label: {
                                Label("Add Account", systemImage: "plus")
                            }
                            Button {
                                showSettings = true
                            } label: {
                                Label("Settings", systemImage: "gearshape")
                            }
                            Button {
                                showFeedback = true
                            } label: {
                                Label("Pls report bugs", systemImage: "ladybug")
                            }
                        }

                        if currentSource == .localStorage {
                            Section {
                                Button(role: .destructive) {
                                    showClearLocalConfirmation = true
                                } label: {
                                    Label("Erase \"Local Library\" in Addit", systemImage: "trash")
                                }
                            }
                        }
                    } label: {
                        // The orb *is* the account button — same menu, same
                        // placement, glass instead of the SF glyph.
                        PlasmaOrb(offset: scrollOffset)
                    }
                }
            }
        }
        .sheet(isPresented: $showAddAlbum, onDismiss: revealAddedAlbum) {
            AddAlbumView { albumToReveal = $0 }
                .scrollIndicators(.hidden)
        }
        .sheet(isPresented: $showCreateAlbum) {
            CreateAlbumView { newAlbum in
                openForEditing(newAlbum)
            }
            .scrollIndicators(.hidden)
        }
        .sheet(item: $addFromProvider) { provider in
            DriveAudioPickerView(
                targetFolderId: "",
                onFilesAdded: { files in
                    Task { await createLocalAlbumFromDriveFiles(files, from: provider) }
                },
                provider: provider
            )
            .scrollIndicators(.hidden)
        }
        .sheet(item: $copyFromProvider) { provider in
            CopyAlbumFromDriveView(
                onCopy: { folder, audioFiles in
                    Task {
                        await copyDriveAlbumToLocal(
                            folder: folder, audioFiles: audioFiles, from: provider
                        )
                    }
                },
                provider: provider
            )
            .scrollIndicators(.hidden)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .scrollIndicators(.hidden)
        }
        .sheet(isPresented: $showFeedback) {
            FeedbackSheet()
                .scrollIndicators(.hidden)
        }
        // Adding an account from this menu could fail silently — the alert on
        // SignInView only covers the signed-out screen, so a failed "Add
        // Account" just left the switcher unchanged with nothing said, which
        // reads as the app ignoring you.
        .alert("Couldn't Add Account", isPresented: Binding(
            get: { authService.signInError != nil },
            set: { if !$0 { authService.signInError = nil } }
        )) {
            Button("OK", role: .cancel) { authService.signInError = nil }
        } message: {
            Text(authService.signInError ?? "")
        }
        .fileImporter(
            isPresented: $showLocalImporter,
            allowedContentTypes: [.audio, .folder],
            allowsMultipleSelection: true
        ) { result in
            Task { await handleLocalImport(result) }
        }
        .overlay {
            if isImportingLocal {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .overlay {
                        VStack(spacing: 12) {
                            LoadingIndicator()

                            if importProgress.total > 0 {
                                Text("Track \(importProgress.current) of \(importProgress.total)")
                                    .font(.uiSubheadline.bold())

                                Text(importProgress.trackName)
                                    .font(.uiCaption)
                                    .foregroundStyle(.secondary)
                                    .fadingTruncation()

                                // Progress bar
                                GeometryReader { geo in
                                    let fraction = CGFloat(importProgress.current) / CGFloat(max(importProgress.total, 1))
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.primary.opacity(0.1))
                                        Capsule()
                                            .fill(Color.primary.opacity(0.5))
                                            .frame(width: geo.size.width * fraction)
                                            .animation(.easeInOut(duration: 0.3), value: importProgress.current)
                                    }
                                }
                                .frame(height: 4)
                                .padding(.horizontal, 4)
                            } else {
                                Text("Importing...")
                                    .font(.uiSubheadline)
                            }
                        }
                        .frame(width: 220)
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
            }
        }
        .alert("Are you sure?", isPresented: $showSignOutConfirmation) {
            Button("Sign Out", role: .destructive) {
                if let email = accountToSignOut {
                    signOutAndClearData(for: email)
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Your library and downloads for this account will be erased, but no cloud data will be modified.")
        }
        .alert("Erase \"Local Library\"?", isPresented: $showClearLocalConfirmation) {
            Button("Erase", role: .destructive) {
                clearLocalStorage()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("All imported albums and audio files will be permanently deleted.\n\nThis applies only to your \"Local Library\" within Addit, and will not modify any data outside of Addit, or data in your other Addit libraries.")
        }
        .task {
            initializeDisplayOrder()
            pruneEmptyFolders()
        }
        .folderWatchChecks(for: watchAccount) { watchTargets }
        // Keyed on the in-use accounts, so switching accounts re-reads and
        // nothing else does. Quotas move slowly; once per appearance and per
        // switch is plenty, and it keeps the network off the path of simply
        // opening the menu.
        .task(id: inUseAccountKey) {
            await refreshStorageQuotas()
        }
        // The dock rides *inside* the reserved band rather than in an overlay
        // over it. A `safeAreaInset`'s content is laid out with its bottom on
        // the safe-area edge, which is the one thing `dockBottomPadding` is
        // measured from — an overlay attached outside this modifier would be
        // inset by the band as well and count the same distance twice.
        .safeAreaInset(edge: .bottom) {
            ZStack(alignment: .bottom) {
                // The reserve itself: the pill's height when it's there, plus
                // the dock's, so the last row of covers clears both instead
                // of hiding under them.
                Color.clear
                    .frame(height: bottomOverlayInset)
                    .allowsHitTesting(false)

                // Arranging has its own Done chrome and no use for buttons
                // that push new albums onto the grid being rearranged.
                if !arranger.isArranging && !arranger.isLibraryBarCleared {
                    dock
                        .padding(.bottom, dockBottomPadding)
                        // Off the keyboard and back to its rest as the
                        // keyboard goes, rather than a jump.
                        .animation(Self.dockMorph, value: isKeyboardShown)
                }
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardWillShowNotification) {
                isKeyboardShown = true
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardWillHideNotification) {
                isKeyboardShown = false
            }
        }
        // Outside the inset, so an open folder dims the dock's band too.
        .overlay { folderOverlay(arrangement) }
        .overlay { LiftedItemLayer(arranger: arranger) }
        // Every grid, the open folder and the lifted card report positions in
        // this one space — the whole library, overlays included.
        .coordinateSpace(LibraryArranger.coordinateSpace)
        // Emptied from under it (its last album removed), an open folder
        // closes rather than standing open around nothing. Not mid-drag: that
        // case is the drag's to finish, and it does.
        .onChange(of: openFolderAlbumCount(arrangement)) { _, count in
            if count == 0, arranger.openFolderID != nil, !arranger.isBusy {
                closeFolder()
            }
        }
        .prompt(
            "Rename Folder",
            isPresented: $showFolderRename,
            presenting: folderBeingRenamed,
            placeholder: "Folder Name",
            text: $folderNameDraft
        ) { folder in
            let name = folderNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            folder.name = name
            try? modelContext.save()
        }
        .alert(
            "Remove \u{201C}\(albumPendingRemoval?.name ?? "")\u{201D}?",
            isPresented: Binding(
                get: { albumPendingRemoval != nil },
                set: { if !$0 { albumPendingRemoval = nil } }
            ),
            presenting: albumPendingRemoval
        ) { album in
            Button("Remove", role: .destructive) { removeAlbum(album) }
            Button("Cancel", role: .cancel) { }
        } message: { album in
            Text(removalMessage(for: album))
        }
        // A removed album discarded from its own page's offer, sent once the
        // page is gone. Through `removeAlbum` like any other removal, which
        // also drops a sort's undo that still holds the album. Not while a
        // route still does: a page covered by another, rather than popped,
        // would read the deleted album when it came back.
        .onReceive(NotificationCenter.default.publisher(for: .removedAlbumDiscarded)) { note in
            guard let id = note.object as? PersistentIdentifier,
                  let album = albums.first(where: { $0.persistentModelID == id }),
                  !libraryPath.contains(.album(album)) else { return }
            removeAlbum(album)
        }
    }

    private func clearLocalStorage() {
        // Delete all local albums from SwiftData
        let localAlbums = albums.filter { $0.isLocal }

        // Evict every local track, not just the playing one: a local track
        // sitting in the user queue behind a Drive track was left dangling by
        // the old "pause if the current track is local" check.
        playerService.forget(trackIds: Set(localAlbums.flatMap { $0.tracks }.map(\.googleFileId)))

        for album in localAlbums {
            modelContext.delete(album)
        }
        for folder in folders where folder.storageSource == .localStorage {
            modelContext.delete(folder)
        }
        try? modelContext.save()

        // Wipe the entire LocalAlbums directory
        let localBase = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalAlbums", isDirectory: true)
        try? FileManager.default.removeItem(at: localBase)
    }

    func removeAlbum(_ album: Album) {
        // A sort's undo holds this album; the order it would restore no
        // longer describes the library once it's gone.
        arranger.sortUndo = nil
        // Both of these read the records, so both run *before* the delete.
        // The player holds Track model objects; left in its queue they'd be
        // detached models it would trap on at the next gapless preload.
        playerService.forget(trackIds: Set(album.tracks.map(\.googleFileId)))
        // Files second, while the record can still say which ones. The cascade
        // rule on `Album.tracks` deletes rows, not bytes.
        LibraryCleanup.purge(album, cache: cacheService, art: albumArtService)
        modelContext.delete(album)
        do {
            try modelContext.save()
            #if DEBUG
            print("[Library] Album deleted successfully: \(album.name)")
            #endif
        } catch {
            #if DEBUG
            print("[Library] Failed to save after delete: \(error)")
            #endif
        }
    }

    private func handleLocalImport(_ result: Result<[URL], Error>) async {
        guard case .success(let urls) = result, !urls.isEmpty else { return }

        await MainActor.run { isImportingLocal = true }

        let fm = FileManager.default
        let localBase = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalAlbums", isDirectory: true)
        try? fm.createDirectory(at: localBase, withIntermediateDirectories: true)

        let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "aiff", "flac", "alac", "ogg", "wma", "caf"]

        // Start accessing all security-scoped resources upfront
        var accessedURLs: [URL] = []
        for url in urls {
            if url.startAccessingSecurityScopedResource() {
                accessedURLs.append(url)
            }
        }
        defer {
            for url in accessedURLs {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // Collect audio files — if a folder was selected, scan it; otherwise use files directly
        var audioFilesByAlbum: [(albumName: String, files: [URL])] = []

        for url in accessedURLs {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isDir)

            if isDir.boolValue {
                // Folder selected — treat as one album
                let folderName = url.lastPathComponent
                let contents = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                let audioFiles = contents.filter { audioExtensions.contains($0.pathExtension.lowercased()) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                if !audioFiles.isEmpty {
                    audioFilesByAlbum.append((albumName: folderName, files: audioFiles))
                }
            } else if audioExtensions.contains(url.pathExtension.lowercased()) {
                // Individual files — group into one album
                audioFilesByAlbum.append((albumName: url.deletingPathExtension().lastPathComponent, files: [url]))
            }
        }

        // Merge individual files selected together into one album if multiple
        let singleFiles = audioFilesByAlbum.filter { $0.files.count == 1 && !accessedURLs.contains(where: { u in
            var isDir: ObjCBool = false
            fm.fileExists(atPath: u.path, isDirectory: &isDir)
            return isDir.boolValue
        })}
        if singleFiles.count > 1 {
            let merged = singleFiles.flatMap { $0.files }
            audioFilesByAlbum.removeAll { $0.files.count == 1 }
            let existingCount = albums.filter { $0.isLocal }.count
            audioFilesByAlbum.append((albumName: "Imported Album \(existingCount + 1)", files: merged))
        }

        var createdAlbums: [Album] = []
        for (albumName, files) in audioFilesByAlbum {
            let albumId = UUID().uuidString
            let albumDir = localBase.appendingPathComponent(albumId, isDirectory: true)
            try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

            let album = Album(
                googleFolderId: "local_\(albumId)",
                name: albumName,
                trackCount: files.count,
                dateAdded: .now,
                canEdit: true,
                isFolderOwner: true,
                displayOrder: (albums.map(\.displayOrder).max() ?? 0) + 1,
                storageSource: .localStorage
            )
            modelContext.insert(album)
            createdAlbums.append(album)

            for (index, fileURL) in files.enumerated() {
                let fileName = fileURL.lastPathComponent
                await MainActor.run {
                    importProgress = (current: index + 1, total: files.count, trackName: fileName)
                }
                let destURL = albumDir.appendingPathComponent(fileName)

                // Copy file to app's local storage (read/write to avoid sandbox restrictions)
                if !fm.fileExists(atPath: destURL.path) {
                    if let data = try? Data(contentsOf: fileURL) {
                        try? data.write(to: destURL)
                    }
                }

                let fileSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
                let mimeType = mimeTypeForExtension(destURL.pathExtension)

                let track = Track(
                    googleFileId: "local_\(UUID().uuidString)",
                    name: fileName,
                    album: album,
                    mimeType: mimeType,
                    fileSize: fileSize,
                    trackNumber: index + 1,
                    localFilePath: "LocalAlbums/\(albumId)/\(fileName)"
                )
                modelContext.insert(track)
            }
        }

        try? modelContext.save()
        await MainActor.run { isImportingLocal = false; importProgress = (0, 0, "") }
    }

    private func createEmptyLocalAlbum() {
        let existingCount = albums.filter { $0.isLocal }.count
        let albumId = UUID().uuidString
        let fm = FileManager.default
        let albumDir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalAlbums", isDirectory: true)
            .appendingPathComponent(albumId, isDirectory: true)
        try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let album = Album(
            googleFolderId: "local_\(albumId)",
            name: "Imported Album \(existingCount + 1)",
            trackCount: 0,
            dateAdded: .now,
            canEdit: true,
            isFolderOwner: true,
            displayOrder: (albums.map(\.displayOrder).max() ?? 0) + 1,
            storageSource: .localStorage
        )
        modelContext.insert(album)
        try? modelContext.save()
        openForEditing(album)
    }

    private func createLocalAlbumFromDriveFiles(
        _ files: [DriveItem], from provider: AccountProvider
    ) async {
        guard !files.isEmpty else { return }
        await MainActor.run { isImportingLocal = true }

        // The picked files belong to the cloud chosen in "Add from…", which
        // needn't be the active account — downloading through `driveService`
        // would hit the wrong drive.
        let driveService = cloudRouter.service(for: provider.storageSource)

        let fm = FileManager.default
        let existingCount = albums.filter { $0.isLocal }.count
        let albumId = UUID().uuidString
        let albumDir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalAlbums", isDirectory: true)
            .appendingPathComponent(albumId, isDirectory: true)
        try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        let album = Album(
            googleFolderId: "local_\(albumId)",
            name: "Imported Album \(existingCount + 1)",
            trackCount: files.count,
            dateAdded: .now,
            canEdit: true,
            isFolderOwner: true,
            displayOrder: (albums.map(\.displayOrder).max() ?? 0) + 1,
            storageSource: .localStorage
        )
        modelContext.insert(album)

        for (index, file) in files.enumerated() {
            do {
                await MainActor.run {
                    importProgress = (current: index + 1, total: files.count, trackName: file.name)
                }
                let data = try await driveService.downloadFileData(fileId: file.id)
                let destURL = albumDir.appendingPathComponent(file.name)
                try data.write(to: destURL)

                let track = Track(
                    googleFileId: "local_\(UUID().uuidString)",
                    name: file.name,
                    album: album,
                    mimeType: file.mimeType,
                    fileSize: Int64(data.count),
                    trackNumber: index + 1,
                    localFilePath: "LocalAlbums/\(albumId)/\(file.name)"
                )
                modelContext.insert(track)
            } catch {
                #if DEBUG
                print("Failed to download Drive file \(file.name): \(error)")
                #endif
            }
        }

        try? modelContext.save()
        await MainActor.run { isImportingLocal = false; importProgress = (0, 0, "") }
    }

    private func copyDriveAlbumToLocal(
        folder: DriveItem, audioFiles: [DriveItem], from provider: AccountProvider
    ) async {
        await MainActor.run { isImportingLocal = true }

        // The source cloud is whichever one the user picked in "Copy from…",
        // which needn't be the active account — reading through `driveService`
        // here would list and download from the wrong drive entirely.
        let driveService = cloudRouter.service(for: provider.storageSource)

        let fm = FileManager.default
        let albumId = UUID().uuidString
        let albumDir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalAlbums", isDirectory: true)
            .appendingPathComponent(albumId, isDirectory: true)
        try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        // Fetch all audio files from the folder (handle pagination)
        var allAudioFiles: [DriveItem] = []
        var pageToken: String? = nil
        repeat {
            do {
                let response = try await driveService.listAudioFiles(inFolder: folder.id, pageToken: pageToken)
                allAudioFiles.append(contentsOf: response.files)
                pageToken = response.nextPageToken
            } catch {
                #if DEBUG
                print("[CopyFromDrive] Failed to list audio files: \(error)")
                #endif
                break
            }
        } while pageToken != nil

        #if DEBUG
        print("[CopyFromDrive] Found \(allAudioFiles.count) audio files in \(folder.name)")
        #endif

        // Download all audio files to disk first, before inserting anything into SwiftData
        struct DownloadedTrack {
            let name: String
            let mimeType: String
            let fileSize: Int64
            let relativePath: String
        }
        var downloadedTracks: [DownloadedTrack] = []

        for (index, file) in allAudioFiles.enumerated() {
            do {
                await MainActor.run {
                    importProgress = (current: index + 1, total: allAudioFiles.count, trackName: file.name)
                }
                let data = try await driveService.downloadFileData(fileId: file.id)
                guard !data.isEmpty else {
                    #if DEBUG
                    print("[CopyFromDrive] Empty data for \(file.name), skipping")
                    #endif
                    continue
                }
                let destURL = albumDir.appendingPathComponent(file.name)
                try data.write(to: destURL)
                downloadedTracks.append(DownloadedTrack(
                    name: file.name,
                    mimeType: file.mimeType,
                    fileSize: Int64(data.count),
                    relativePath: "LocalAlbums/\(albumId)/\(file.name)"
                ))
            } catch {
                #if DEBUG
                print("[CopyFromDrive] Failed to download \(file.name): \(error)")
                #endif
            }
        }
        #if DEBUG
        print("[CopyFromDrive] Downloaded \(downloadedTracks.count)/\(allAudioFiles.count) tracks")
        #endif

        // Fetch metadata from .addit-data
        var albumArtist: String?
        var tracklist: [String]?
        do {
            if let additDataItem = try await driveService.findFile(named: ".addit-data", inFolder: folder.id) {
                let data = try await driveService.downloadFileData(fileId: additDataItem.id)
                let metadata = try JSONDecoder().decode(AdditMetadata.self, from: data)
                albumArtist = metadata.artist
                tracklist = metadata.tracklist
            }
        } catch {
            #if DEBUG
            print("[CopyFromDrive] Failed to fetch .addit-data: \(error)")
            #endif
        }

        // Fetch cover image
        var coverRelativePath: String?
        do {
            if let coverItem = try await driveService.findCoverImage(inFolder: folder.id) {
                let coverData = try await driveService.downloadFileData(fileId: coverItem.id)
                let coverURL = albumDir.appendingPathComponent("cover.jpg")
                try coverData.write(to: coverURL)
                coverRelativePath = "LocalAlbums/\(albumId)/cover.jpg"
            }
        } catch {
            #if DEBUG
            print("[CopyFromDrive] Failed to fetch cover: \(error)")
            #endif
        }

        // Now insert everything into SwiftData in one batch
        let album = Album(
            googleFolderId: "local_\(albumId)",
            name: folder.name,
            artistName: albumArtist,
            trackCount: downloadedTracks.count,
            dateAdded: .now,
            canEdit: true,
            isFolderOwner: true,
            displayOrder: (albums.map(\.displayOrder).max() ?? 0) + 1,
            storageSource: .localStorage
        )
        album.localCoverPath = coverRelativePath
        if let tracklist, !tracklist.isEmpty {
            album.cachedTracklist = tracklist
        }
        modelContext.insert(album)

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
                album: album,
                mimeType: dl.mimeType,
                fileSize: dl.fileSize,
                trackNumber: trackNumber,
                localFilePath: dl.relativePath
            )
            modelContext.insert(track)
        }

        try? modelContext.save()
        #if DEBUG
        print("[CopyFromDrive] Saved album with \(downloadedTracks.count) tracks")
        #endif
        await MainActor.run { isImportingLocal = false; importProgress = (0, 0, "") }
    }

    private func mimeTypeForExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "aac": return "audio/aac"
        case "aiff", "aif": return "audio/aiff"
        case "flac": return "audio/flac"
        case "ogg": return "audio/ogg"
        case "caf": return "audio/x-caf"
        default: return "audio/mpeg"
        }
    }

    private func initializeDisplayOrder() {
        let needsInit = albums.count > 1 && albums.allSatisfy { $0.displayOrder == 0 }
        guard needsInit else { return }
        let sorted = albums.sorted { $0.dateAdded > $1.dateAdded }
        for (index, album) in sorted.enumerated() {
            album.displayOrder = index
        }
        try? modelContext.save()
    }

    private func signOutAndClearData(for email: String? = nil) {
        let targetEmail = email ?? authService.userEmail
        guard let targetEmail else { return }
        let isCurrentAccount = targetEmail == authService.userEmail
        let accountId = AccountManager.storageIdentifier(for: targetEmail)

        // Evict this account's tracks from the player before its store goes.
        // Gated on `isCurrentAccount` before, which left the same dangling
        // models behind when the signed-out account merely had something in
        // the queue — the libraries are parallel, so a Google track can be
        // playing while you sign a Microsoft account out.
        playerService.forget(
            trackIds: Set(
                albums.filter { $0.accountId == accountId }
                    .flatMap { $0.tracks }
                    .map(\.googleFileId)
            )
        )

        // Clear this account's caches
        try? cacheService.clearCache(for: accountId)
        albumArtService.clearCache(for: accountId)
        folderWatch.forget(accountKey: accountId)

        // Remove Drive albums belonging to this account from the shared store
        AccountContainerView.removeStore(for: targetEmail)

        // Remove account and sign out
        let removedProvider = authService.accountManager.accounts
            .first(where: { $0.email == targetEmail })?.provider
        let remainingAccounts = authService.accountManager.accounts.filter { $0.email != targetEmail }
        authService.removeAccount(email: targetEmail)

        // If we signed out the current account, move to another one —
        // preferring the same provider so the viewed library survives —
        // and align the library selection with wherever we land.
        if isCurrentAccount {
            let next = remainingAccounts.first(where: { $0.provider == removedProvider })
                ?? remainingAccounts.first
            if let next {
                storageSource = next.provider.storageSource.rawValue
                Task { await authService.switchAccount(to: next.email) }
            } else {
                storageSource = StorageSource.localStorage.rawValue
            }
        }
    }

}

struct AlbumCard: View {
    let album: Album
    var coverSize: CGFloat = 148
    /// The card's row in the library's grid, where labels come and go with the
    /// scroll (`LibraryLabelLine`). Nil wherever the label simply stays.
    var row: Int? = nil

    /// The title/artist block under the cover, and the gap above it. Named
    /// because the arrange grid does its hit-testing in arithmetic rather than
    /// by asking cells where they are, and a folder card has to stand exactly
    /// as tall as this one for that arithmetic to hold.
    static let labelHeight: CGFloat = 36
    static let labelSpacing: CGFloat = 4
    /// Everything a card adds below its cover, label showing.
    static let labelBlock: CGFloat = labelSpacing + labelHeight

    private var subtitle: String {
        let trimmedArtist = album.artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedArtist.isEmpty ? "Unknown Artist" : trimmedArtist
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AlbumArtworkThumbnail(album: album, size: coverSize)

            LibraryCardLabel(row: row) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(album.name)
                        // Medium, matching the list and arrange rows. Geist ships a
                        // drawn Medium cut, so this is a real weight rather than a
                        // synthesised one.
                        .font(.uiSubheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .fadingTruncation()

                    Text(subtitle)
                        .font(.uiCaption)
                        .foregroundStyle(.secondary)
                        .fadingTruncation()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.labelHeight, alignment: .top)
                // Indent the text block to visually align with the cover's
                // rounded corners (its straight edge reads inset from x=0).
                // Symmetric padding also pulls the trailing fade in by the same
                // amount, keeping the right edge balanced with the left.
                .padding(.horizontal, 4)
            }
        }
        .frame(width: coverSize)
        // Named in words rather than by the label: in the grid the label is
        // hidden on most rows, and VoiceOver would be left a nameless cover.
        // Outlined by the card, too — left to itself VoiceOver rings the
        // hidden label's text as well, hanging into the next row.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([album.name, subtitle].joined(separator: ", "))
        .contentShape(.accessibility, Rectangle())
    }
}
extension EnvironmentValues {
    /// How much of a cover's hairline (`AlbumArtworkThumbnail.edge`) shows:
    /// 1 at rest, and next to nothing on covers an opening or closing folder
    /// is moving (`FolderZoom`). They're drawn at one size and scaled, so a
    /// 1pt line comes out 2pt on a tile's cover flying out to full size and
    /// half that on the panel's growing in, and changed width at the
    /// hand-over between them. (The flicker there was the placeholder under
    /// the art; see the cover's `body`.)
    @Entry var coverEdgeOpacity: Double = 1
}

struct AlbumArtworkThumbnail: View {
    let album: Album
    var size: CGFloat = 148
    /// `defaultCornerRadius` everywhere a cover is drawn on its own; a list
    /// row's, and the minis on a list row's folder tile, take
    /// `rowCornerRadius`.
    var cornerRadius: CGFloat = defaultCornerRadius
    /// The album page's cover corner (`AlbumDetailView.coverCorner`), the same
    /// 12pt rather than the same proportion — so on a library cover, under
    /// half that one's width, it reads rounder. On trial since 2026-11-12, at
    /// the user's ask for "a little more rounded"; it was Cosmos's 3¼pt,
    /// measured off a screenshot of its grid. Every cover in the library —
    /// grid, open folder, canvas, the card in hand — and the folder tiles
    /// among them share it.
    static let defaultCornerRadius: CGFloat = 12
    /// A list row's 48pt cover: the old 3¼pt, which on a cover that size is
    /// about the grid's proportion — 12pt there is a quarter of the side.
    static let rowCornerRadius: CGFloat = 3.25

    /// The corner for a cover, or a folder tile's mini, on a tile `side`
    /// across: a list row's below the grid's sizes.
    static func cornerRadius(forTile side: CGFloat) -> CGFloat {
        side >= 100 ? defaultCornerRadius : rowCornerRadius
    }
    /// The hairline round every cover: `GlassRim`'s base line, the one folder
    /// tiles draw under their gyro lobe, so a cover and a folder share an
    /// edge. Light in dark mode — a dark sleeve on the dark background is what
    /// it has to find, and light mode's dark line (light is a developer
    /// setting, off by default) would vanish into exactly those covers.
    /// White at 8% at first (2026-10-01), "super duper faint" as asked;
    /// raised to the rim's 12% the next day for a touch more edge.
    static func edge(_ scheme: ColorScheme) -> Color {
        GlassRim<RoundedRectangle>.hairline(scheme)
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.coverEdgeOpacity) private var edgeOpacity
    @Environment(\.modelContext) private var modelContext
    @Environment(\.displayScale) private var displayScale
    @Environment(AlbumArtService.self) private var albumArtService
    @Environment(ThemeService.self) private var themeService
    @State private var image: UIImage?

    /// The cover is fetched at the size it is *drawn* at, not the size it was
    /// stored at — see `AlbumArtService`'s thumbnail cache for what that fixes.
    ///
    /// Rounded up to a multiple of 64 so that the handful of places covers
    /// appear (48pt rows, grid cells that vary with screen width) collapse onto
    /// a few cache entries instead of one per device. Rounding *up* keeps the
    /// thumbnail at or above its drawn size, so it's never being scaled up.
    private var thumbnailPixels: Int {
        let exact = size * displayScale
        return max(64, Int((exact / 64).rounded(.up)) * 64)
    }

    /// What the cover is fetched *for*: the art it should be showing, and the
    /// size it is being drawn at.
    ///
    /// The pixel size belongs in here, and leaving it out is a bug with a very
    /// specific look. A cell laid out before its container's width is known
    /// fetches a thumbnail for that provisional size and caches it; when the
    /// real width arrives, `size` changes and `thumbnailPixels` with it, but
    /// nothing re-asks — the task has already run and its id hasn't moved.
    /// The cell is then stranded holding a thumbnail built for a size it is no
    /// longer drawn at, and the only thing that has ever fixed it is scrolling
    /// the cell out of the grid and back so it is rebuilt from scratch.
    ///
    /// Sizes bucket to multiples of 64 before they reach here, so this changes
    /// when the cover genuinely needs re-sampling — a rotation, the list/grid
    /// toggle, a first layout — and not for every point of width.
    private var artworkTaskID: String {
        let refreshMarker = albumArtService.lastUpdatedAlbumFolderId == album.googleFolderId
            ? albumArtService.artworkRefreshVersion
            : 0
        return "\(album.coverArtTaskID)-\(refreshMarker)-\(album.localCoverPath ?? "")-\(thumbnailPixels)"
    }

    /// Below this, a cover is being laid out by a pass that hasn't been given
    /// its real room yet, not drawn: the smallest real ones are a folder row's
    /// minis, ~17pt. Art fetched for those passes is a 64px thumbnail, and
    /// a cell left holding one draws it blurry once it's full size — so none
    /// is fetched, and nothing small is there to be left holding.
    private static let smallestRealSize: CGFloat = 12
    private var isRealSize: Bool { size >= Self.smallestRealSize }

    /// What the art service already holds for this cover at this size — a
    /// dictionary lookup, nothing that touches the disk.
    private var memoryThumbnail: UIImage? {
        guard isRealSize else { return nil }
        if album.isLocal {
            guard let coverPath = album.resolvedLocalCoverPath else { return nil }
            return albumArtService.cachedThumbnail(atPath: coverPath, pixelSize: thumbnailPixels)
        }
        guard let coverFileId = album.coverFileId else { return nil }
        return albumArtService.cachedThumbnail(for: coverFileId, pixelSize: thumbnailPixels)
    }

    var body: some View {
        // A cover already in memory is drawn on this view's very first frame.
        // It used to be fetched in `onAppear`, which runs a frame too late: a
        // new copy of a cover on screen — the card lifted into your hand, the
        // covers flying out of an opening folder — drew the placeholder
        // first, and the lift's spring then crossfaded the art in over it, a
        // grey flash at the start of every drag. Anything that would touch
        // the disk still waits for the task below.
        let shown = image ?? memoryThumbnail
        // The placeholder only while there's no art, never under it. An
        // opacity on a cover is applied to each of its layers, not to the
        // finished picture, so a cover part-way through a fade showed the
        // tinted fill through its own art: every cover an opening or closing
        // folder handed from one copy to another went pale for the frames of
        // the hand-over, its edges most of all (seen frame by frame in a
        // simulator recording, 2026-10-28).
        ZStack {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                LinearGradient(
                    colors: [themeService.accentColor.opacity(0.6), themeService.accentColor.opacity(0.3)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "music.note")
                    .font(.ui(size * 0.27))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // A still hairline, so a cover with dark edges still separates
            // from the background — what `GlassRim` did, less the gyro lobe. The
            // lobe stays on folder tiles, which it now singles out; on every
            // cover it was a GPU-drawn layer apiece that every tilt redrew,
            // under the very grids that arranging and folders animate.
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Self.edge(colorScheme), lineWidth: 1)
                    .opacity(edgeOpacity)
                    .allowsHitTesting(false)
            }
            // Every `image =` here waits for its task to still be current.
            // A task this id has replaced is cancelled, but cancelling doesn't
            // stop a decode already under way: it still returns, and assigning
            // it then lays a stale thumbnail over the one that replaced it.
            // That's how covers came up blurry at random. The grid's first
            // layout can be a few points wide, so every cover asks for a 64px
            // thumbnail before its real size; whenever that small decode
            // finished second, it won, and stayed until the cell was rebuilt.
            .task(id: artworkTaskID) {
                guard isRealSize else { return }
                if album.isLocal {
                    if let coverPath = album.resolvedLocalCoverPath {
                        let thumbnail = await albumArtService.thumbnail(
                            atPath: coverPath, pixelSize: thumbnailPixels
                        )
                        guard !Task.isCancelled else { return }
                        image = thumbnail
                    }
                    return
                }

                // Known cover: straight to the thumbnail, which downloads the
                // original first if this device has never seen it. Nothing to
                // persist in this case — `resolveAlbumArt` would take the same
                // early exit, having decoded the full-size image to do it.
                if let coverFileId = album.coverFileId {
                    if let thumbnail = await albumArtService.thumbnail(
                        for: coverFileId, pixelSize: thumbnailPixels
                    ) {
                        guard !Task.isCancelled else { return }
                        image = thumbnail
                        return
                    }
                }

                // No cover on record: this is the discovery path, and the only
                // one that has anything to write back. What it finds is true at
                // any size, so it's recorded even if this task has been
                // replaced; only the picture waits for the task to be current.
                let resolution = await albumArtService.resolveAlbumArt(for: album)
                albumArtService.applyResolution(resolution, to: album, modelContext: modelContext)
                if let found = resolution.resolvedCoverItem?.id,
                   let thumbnail = await albumArtService.thumbnail(
                       for: found, pixelSize: thumbnailPixels
                   ) {
                    guard !Task.isCancelled else { return }
                    image = thumbnail
                } else if resolution.image != nil || image == nil {
                    guard !Task.isCancelled else { return }
                    image = resolution.image
                }
            }
    }
}

/// What a fresh library grid is keyed on: a new label effect, another
/// library, or another search starts a new grid at the top.
private struct GridIdentity: Hashable {
    let effect: LibraryLabelEffect
    let library: StorageSource
    /// The search field's text, so each search's matches start from the
    /// first, at rest, with the top rows named. Shown on the library's grid,
    /// they came in wherever the library had been scrolled to: the content
    /// shrank under the offset, the scroll view pulled it back only to the
    /// new end — the last two rows where the top two rest (`gridRunway`) —
    /// and every match before those sat above the screen, nameless too if
    /// the scroll down had put the labels away. Reported as a search for
    /// "deat" finding nothing, now and then (2026-12-03). The library comes
    /// back at its top after a search, like a page you've just opened.
    let query: String
}

/// The list's `GridIdentity`: another library, or another search, starts
/// it at its top.
private struct ListIdentity: Hashable {
    let library: StorageSource
    let query: String
}
