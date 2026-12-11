import SwiftUI

struct SignInView: View {
    @Environment(CloudAuthCoordinator.self) private var authService
    @Environment(ThemeService.self) private var themeService
    /// Flipping this is the whole action — `ContentView` watches the same key
    /// and swaps this screen for the library.
    @AppStorage(AppStorageKey.usesLocalOnly) private var usesLocalOnly = false
    /// Which library the library screen opens on. Written here so that
    /// signing in lands you in the cloud you just signed into: this screen
    /// is reachable with the key already reading `localStorage` (signing out
    /// of the last account leaves it there), and the library's own fallback
    /// can't undo that — Local is a library it CAN render, so it has no
    /// reason to move you off it.
    @AppStorage(AppStorageKey.viewedLibrary) private var viewedLibrary =
        StorageSource.googleDrive.rawValue
    /// Set while Developer settings is replaying this screen over a library
    /// that's still there. Every way out of the screen clears it, which is
    /// why a replay needs no close button of its own.
    @AppStorage(AppStorageKey.replaysSignIn) private var replaysSignIn = false

    /// Side of each provider tile.
    private static let providerTile: CGFloat = 80
    private static let providerShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    /// The mark in a square tile, in a pair sitting side by side.
    ///
    /// The library selector's marks (`StorageSourceLogo`), at rest. They were
    /// the flat ones from the asset catalog while the app's 3D marks were its
    /// own approximations, which as the very first thing on screen read as
    /// something unfamiliar rather than as "Google Drive". Since 2026-11-11
    /// they are the companies' own logos made solid, and square on they are
    /// the logo exactly, so they went in here too (2026-11-12, at the user's
    /// ask) — a sign-in button's whole job is still to be recognised
    /// instantly.
    ///
    /// Both buttons share one treatment. They're peers: nothing about signing
    /// in with Google is more "primary" than signing in with Microsoft, and
    /// weighting one heavier only implied otherwise.
    @ViewBuilder
    private func providerButton(
        source: StorageSource,
        title: String,
        /// Height as a fraction of the tile. Per-mark rather than shared: the
        /// OneDrive cloud is far wider than the Drive triangle, so at equal
        /// height it reads as the bigger of the two. Matching them optically
        /// means not matching them numerically.
        markScale: CGFloat = 0.50,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            // A fixed square rather than one sized by the row: the pair no
            // longer fills the width, so it centres instead. Padding around the
            // mark couldn't set this shape — the two marks have different
            // proportions, so equal padding gives unequal boxes.
            Color.clear
                .frame(width: Self.providerTile, height: Self.providerTile)
                .overlay {
                    // Constrained by height, not width: the OneDrive cloud is
                    // much wider than it is tall and the Drive triangle is
                    // nearly square, so matching widths would make one mark
                    // tower over the other.
                    // Scaled, not framed: the mark re-marches at the size
                    // it's told, so this is what keeps it sharp.
                    StorageSourceLogo(
                        source: source,
                        scale: Self.providerTile * markScale
                            / StorageSourceLogo.footprint(source).height
                    )
                }
                // Liquid Glass, not a grey fill (2026-11-17, at the user's
                // ask). Interactive, so the press is the glass's own response
                // and the plain style keeps the default dimming off it.
                // SwiftUI's glass is fine here: the tiles only move for their
                // arrival, not every frame (see skill://glass-ornaments).
                .glassEffect(.regular.interactive(), in: Self.providerShape)
                .contentShape(Self.providerShape)
        }
        .buttonStyle(.plain)
        // The mark is the whole button now, so the name has to live here or
        // VoiceOver announces an unlabelled image.
        .accessibilityLabel(title)
    }

    /// True while the launch splash still has the screen: the house and the
    /// buttons wait off it, top and bottom, and come in once the field has
    /// gone to black (`AccountContainerView`). The mark is never held back —
    /// it's already there, the splash's own.
    @Environment(\.signInWithheld) private var withheld
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The screen's height, for sending the buttons just past its bottom edge.
    @State private var screenHeight: CGFloat = 0

    var body: some View {
        // The mark is the anchor, in the middle of the whole screen at the
        // splash's size, which is exactly where and how big the splash draws
        // its own — so a launch that lands here hands the mark over without
        // it moving at all, and the page reads as the splash with the rest
        // arriving around it (2026-11-12, at the user's ask: before, the
        // whole page slid in carrying a second copy of the mark). It was
        // 51pt, under a house and over buttons stacked from the top and
        // lifted ~30pt to optical centre; centred on the mark the stack sits
        // about where it did.
        //
        // The house and the mark carry the screen; the buttons stay small.
        // Holding the small parts small is what makes the pair read as the
        // subject and the rest as apparatus. No tagline under the mark
        // (removed 2026-11-12 at the user's ask: "its cheesy").
        ZStack {
            AdditWordmark(size: LoadingSplashView.markSize)
                // Hung off the mark rather than stacked with it, so nothing
                // about them can move it. Alignment guides put the house's
                // bottom 18pt over the mark and the buttons' top 60pt under
                // it; overlays aren't clipped to the mark, and answer taps
                // where they're drawn.
                .overlay(alignment: .top) {
                    DiscoHouse(side: 225)
                        .fixedSize()
                        .modifier(Arrival(withheld: withheld, reduceMotion: reduceMotion,
                                          from: .top, screenHeight: screenHeight))
                        // Outermost: an explicit guide doesn't make it out
                        // through `Arrival`'s `visualEffect`, and the house
                        // landed on the mark's own top edge.
                        .alignmentGuide(.top) { $0[.bottom] + 18 }
                }
                .overlay(alignment: .bottom) {
                    providers
                        .fixedSize(horizontal: false, vertical: true)
                        .modifier(Arrival(withheld: withheld, reduceMotion: reduceMotion,
                                          from: .bottom, screenHeight: screenHeight))
                        .alignmentGuide(.bottom) { $0[.top] - 60 }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The splash's frame: the whole screen, so the two centres agree.
        .ignoresSafeArea()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
        .alert("Sign-In Failed", isPresented: Binding(
            get: { authService.signInError != nil },
            set: { if !$0 { authService.signInError = nil } }
        )) {
            Button("OK", role: .cancel) { authService.signInError = nil }
        } message: {
            Text(authService.signInError ?? "")
        }
    }

    /// The pair of sign-in tiles and the way past them.
    ///
    /// The one real division on the screen, 60pt under the mark, and
    /// deliberately much bigger than the gap above it: house to mark measures
    /// 13–35pt as the house turns, so a separator has to clear 35 by enough to
    /// not read as more of the same rhythm. At the 34 it was, every gap on the
    /// screen was roughly every other gap and the elements read as things
    /// evenly scattered rather than two groups.
    private var providers: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                providerButton(
                    source: .googleDrive,
                    title: "Google Drive"
                ) {
                    Task {
                        if await authService.signInGoogle() {
                            viewedLibrary = StorageSource.googleDrive.rawValue
                            replaysSignIn = false
                        }
                    }
                }

                providerButton(
                    source: .oneDrive,
                    title: "OneDrive",
                    markScale: 0.45
                ) {
                    Task {
                        if await authService.signInMicrosoft() {
                            viewedLibrary = StorageSource.oneDrive.rawValue
                            replaysSignIn = false
                        }
                    }
                }
            }

            // Addit has a real iPhone Storage library, so a cloud account
            // isn't actually required to use the app — only to reach a
            // cloud. Deliberately plain text rather than a third button:
            // it's the fallback, not a peer of the two above.
            // Also the way out of a replay, and it works offline, so a
            // replay never strands you here. With a session still up it
            // leaves the local-only flag alone: set, it would carry on
            // after the replay and land a later sign-out on Local
            // instead of here.
            Button {
                if !authService.isSignedIn { usesLocalOnly = true }
                viewedLibrary = StorageSource.localStorage.rawValue
                replaysSignIn = false
            } label: {
                Text("Or, just use local")
                    .font(.uiSubheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
            }
        }
        // As wide as the pair of tiles, not the mark it hangs from, so the
        // fallback's tap target is the row it reads as.
        .frame(width: Self.providerTile * 2 + 12)
    }
}

/// How the house and the buttons come in after the launch splash: from just
/// past the screen's edge — the house from above, the buttons from below —
/// converging on the mark, which never moves. Animated by whoever flips
/// `withheld` (`AccountContainerView`). With Reduce Motion on they fade in
/// where they stand instead.
private struct Arrival: ViewModifier {
    let withheld: Bool
    let reduceMotion: Bool
    let from: VerticalEdge
    let screenHeight: CGFloat

    func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(withheld ? 0 : 1)
        } else {
            content.visualEffect { [away = withheld, fromTop = from == .top, screenHeight] content, proxy in
                let frame = proxy.frame(in: .global)
                // Just clear of the edge: its bottom on the top of the screen,
                // or its top on the bottom.
                let travel = fromTop ? -frame.maxY : max(screenHeight, frame.maxY) - frame.minY
                return content.offset(y: away ? travel : 0)
            }
        }
    }
}

extension EnvironmentValues {
    /// Set by the launch while its splash still has the screen and is about
    /// to hand over to the sign-in screen in place: the house and the buttons
    /// wait off-screen until it clears (`SignInView.Arrival`).
    @Entry var signInWithheld: Bool = false
}
