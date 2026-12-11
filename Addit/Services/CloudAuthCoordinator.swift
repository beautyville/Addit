import Foundation

/// Unified session facade over `GoogleAuthService` and
/// `MicrosoftAuthService`. Views talk to this instead of a concrete
/// provider service — it exposes the same member names the views used when
/// Google was the only provider (`userEmail`, `isSignedIn`,
/// `accountManager`, `switchAccount`, …) and dispatches to the right
/// provider based on the account's `provider` field.
///
/// Single source of truth for "who is active" is the shared
/// `AccountManager` (owned by GoogleAuthService, also wired into
/// MicrosoftAuthService). The coordinator's computed identity properties
/// validate that the provider service actually has a live session for the
/// active account, so a half-restored state reads as signed out rather
/// than mismatched.
@Observable
final class CloudAuthCoordinator {
    @ObservationIgnored let google: GoogleAuthService
    @ObservationIgnored let microsoft: MicrosoftAuthService

    var isRestoringSession = true
    var isSwitchingAccount = false

    init(google: GoogleAuthService, microsoft: MicrosoftAuthService) {
        self.google = google
        self.microsoft = microsoft
        // One registry for both providers.
        microsoft.accountManager = google.accountManager
    }

    var accountManager: AccountManager { google.accountManager }

    /// Last interactive sign-in failure from either provider, for `SignInView`
    /// to report. Both services used to swallow these, which left a failed
    /// attempt indistinguishable from a cancel — you just landed back on the
    /// buttons with nothing said.
    var signInError: String? {
        get { google.signInError ?? microsoft.signInError }
        set {
            google.signInError = newValue
            microsoft.signInError = newValue
        }
    }

    /// A Google sign-in that came back without Drive — see
    /// `GoogleAuthService.driveAccessRequest`. Google-only: Microsoft's consent
    /// is all or nothing, so a OneDrive sign-in either has files or failed.
    var driveAccessRequest: GoogleAuthService.DriveAccessRequest? { google.driveAccessRequest }

    func grantDriveAccess() async -> GoogleAuthService.DriveAccessOutcome {
        await google.grantDriveAccess()
    }

    func dismissDriveAccessRequest() {
        google.dismissDriveAccessRequest()
    }

    var activeAccount: Account? { accountManager.activeAccount }

    var activeProvider: AccountProvider { activeAccount?.provider ?? .google }

    var userEmail: String? {
        guard let account = activeAccount else { return nil }
        switch account.provider {
        case .google:
            return google.userEmail == account.email ? account.email : nil
        case .microsoft:
            return microsoft.userEmail == account.email ? account.email : nil
        }
    }

    var userName: String? {
        switch activeProvider {
        case .google: return google.userName
        case .microsoft: return microsoft.userName
        }
    }

    var isSignedIn: Bool { userEmail != nil }

    // MARK: - Session lifecycle

    func restorePreviousSignIn() async {
        isRestoringSession = true
        defer { isRestoringSession = false }

        // Libraries are parallel, so restore BOTH providers' sessions —
        // each library's in-use account stays live regardless of which
        // library is being viewed. Google's restore re-registers its user
        // (which re-pins the active account as a side effect), so snapshot
        // the last-viewed account first and re-pin after.
        let lastActive = accountManager.activeAccountEmail

        if let msEmail = accountManager.activeEmail(for: .microsoft),
           let account = accountManager.accounts.first(where: { $0.email == msEmail }) {
            microsoft.restore(email: account.email, name: account.name)
        }
        // Always attempt Google's own cached session — also covers fresh
        // installs / pre-account-manager state. No-ops if none exists.
        await google.restorePreviousSignIn()

        if let lastActive, accountManager.accounts.contains(where: { $0.email == lastActive }) {
            accountManager.setActiveAccount(email: lastActive)
        }
    }

    /// First-time sign-in buttons on SignInView.
    ///
    /// These report success because the caller has somewhere to take you: an
    /// interactive sign-in is a request to see that provider's library, and
    /// cancelling it must leave the viewed library where it was. A `Void`
    /// return left every call site guessing from `accountManager`, which
    /// can't tell "cancelled" from "that account was already signed in".
    @discardableResult
    func signInGoogle() async -> Bool {
        await google.signIn()
    }

    @discardableResult
    func signInMicrosoft() async -> Bool {
        await microsoft.signIn() != nil
    }

    /// Add another account of the given provider without dropping data for
    /// existing accounts. The newly added account becomes active. The other
    /// provider's session is left untouched — sessions coexist; libraries
    /// are parallel, not mutually exclusive.
    @discardableResult
    func addAccount(provider: AccountProvider) async -> Bool {
        switch provider {
        case .google:
            return await google.addAccount()
        case .microsoft:
            return await microsoft.signIn(promptSelectAccount: true) != nil
        }
    }

    /// Whether `provider` has a live session, whichever library is on screen:
    /// the two run in parallel, so a OneDrive library can read Google Drive
    /// and the other way round.
    func hasSession(_ provider: AccountProvider) -> Bool {
        switch provider {
        case .google: google.isSignedIn
        case .microsoft: microsoft.isSignedIn
        }
    }

    /// Signs in to `provider` to reach its files from where the user is —
    /// adding tracks from it to an album kept somewhere else — without
    /// changing the library on screen. Returns whether there's a session now.
    ///
    /// Every interactive sign-in ends by making its account the active one
    /// (it's normally a request to see that library; see `addAccount`), so the
    /// account being viewed is pinned back straight after. Both services
    /// register and activate the new account as their last step before
    /// returning, with no suspension in between, so the flip and the pin land
    /// in one main-actor turn and nothing ever draws the other library. The
    /// new account stays that cloud's in-use one, so its library is a tap
    /// away in the selector afterwards.
    func connect(_ provider: AccountProvider) async -> Bool {
        guard !hasSession(provider) else { return true }
        let viewing = accountManager.activeAccountEmail
        switch provider {
        case .google: _ = await google.signIn()
        case .microsoft: _ = await microsoft.signIn()
        }
        if let viewing, viewing != accountManager.activeAccountEmail,
           accountManager.accounts.contains(where: { $0.email == viewing }) {
            accountManager.setActiveAccount(email: viewing)
        }
        return hasSession(provider)
    }

    /// Switch to an already-registered account of either provider. Only
    /// needed for changing WHICH account backs a provider's library (e.g.
    /// google1 → google2); flipping between libraries goes through the
    /// synchronous `selectProvider` instead and never lands here.
    func switchAccount(to email: String) async {
        guard email != userEmail,
              let target = accountManager.accounts.first(where: { $0.email == email }) else { return }
        isSwitchingAccount = true
        defer { isSwitchingAccount = false }

        switch target.provider {
        case .google:
            await google.switchAccount(to: email)
        case .microsoft:
            if microsoft.switchTo(email: email, name: target.name) {
                accountManager.setActiveAccount(email: email)
            } else {
                // Keychain entry gone (e.g. revoked) — needs interactive
                // sign-in to re-establish.
                if let signedInEmail = await microsoft.signIn(promptSelectAccount: true),
                   signedInEmail == email {
                    accountManager.setActiveAccount(email: email)
                }
            }
        }
    }

    /// Point the active account at `provider`'s in-use account —
    /// synchronously. This is the library flip: because both providers'
    /// sessions stay live in parallel, viewing a different cloud library
    /// is pure state (no auth call, no spinner, no async gap). Returns
    /// false when no account of that provider exists at all, in which case
    /// the caller should offer sign-in. In the rare case where the
    /// provider's session doesn't match its in-use account (revoked, etc.)
    /// this falls back to a full async switch, which may prompt.
    @discardableResult
    func selectProvider(_ provider: AccountProvider) -> Bool {
        guard let email = accountManager.activeEmail(for: provider)
                ?? accountManager.accounts.first(where: { $0.provider == provider })?.email else {
            return false
        }
        let sessionEmail = provider == .google ? google.userEmail : microsoft.userEmail
        if sessionEmail?.lowercased() == email.lowercased() {
            accountManager.setActiveAccount(email: email)
        } else {
            Task { await switchAccount(to: email) }
        }
        return true
    }

    /// Remove an account and its session material. The caller (account
    /// switcher UI) is responsible for switching to another account
    /// afterwards, matching the existing Google-only flow.
    func removeAccount(email: String) {
        guard let account = accountManager.accounts.first(where: { $0.email == email }) else { return }
        switch account.provider {
        case .google:
            // Handles sign-out if active AND removes from the manager.
            google.removeAccount(email: email)
        case .microsoft:
            microsoft.removeAccount(email: email)
            accountManager.removeAccount(email: email)
        }
    }

    func signOut() {
        google.signOut()
        microsoft.deactivate()
    }
}
