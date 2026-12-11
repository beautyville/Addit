---
name: cloud-services
description: How Addit talks to Google Drive and OneDrive and keeps working when that goes badly — which Google sessions are accepted (the drive-scope gate and the Drive-access card), keeping the session through an offline launch, CloudSession (never reusing a dead connection), resumable Drive uploads, background transfers (TransferService, ActivityRing, adding tracks from edit mode), and removed albums (the sync's gone check, keeping a copy from the phone's downloads). READ THIS before editing GoogleAuthService, CloudAuthCoordinator, DriveAccessPrompt, the request or upload code in GoogleDriveService/OneDriveService, TransferService, AlbumDetailView's sync, or AlbumDetailView+KeepCopy.
---

# Cloud services (Addit)

Each rule here exists because of a specific failure in the field, named where
it's described. The pattern is the same throughout: the network or the
provider's SDK misbehaves quietly, and the app has to notice and say so rather
than leave a library that looks fine and does nothing.

## Which Google sessions are accepted

`GoogleAuthService.adopt(_:)` is the only way into a session, and it requires
the `drive` scope. Never assign `currentUser` directly.

Google's consent screen shows Drive as its own checkbox, unticked, and the
sign-in succeeds whether or not it gets ticked. Taking that session let people
into a library where nothing played and no cover loaded (2026-09-28, when the
move to production had everyone sign in again). So a session without Drive is
never adopted; it becomes `driveAccessRequest` (`.unticked`), and
`DriveAccessPrompt.swift` draws a card over whatever is on screen that sends
the user back to Google for that one permission (`addScopes`: same account, no
chooser).

The same card covers a registered account whose saved session is gone
(`.signedOut`): Google refusing the refresh token (`invalid_grant`: access
revoked, or one of the seven-day tokens issued while the OAuth app was in
Testing), or nothing in the keychain (a phone restored from a backup brings the
accounts list but not the keychain). **Never a network error**:
`isLostSession` is deliberately narrow, because being offline fails the same
calls. "Not now" keeps the session of an account that has a library here, so
the next launch asks again, but signs out a first sign-in abandoned half-way.

## An offline launch keeps the session

The SDK's `restorePreviousSignIn()` refreshes any token within ten minutes of
expiry, which is most launches, and offline that refresh fails the whole
restore. That signed Google users out of the albums they'd downloaded to play
offline. `restoreSavedSession()` catches the network failure and takes the
saved session unrefreshed; `validAccessToken()` refreshes it on the first
request once there's a connection, which is also where a session that turns out
to be dead raises the card. It reaches the SDK's private
`restorePreviousSignInNoRefresh` by selector, checked with `responds(to:)`:
**recheck it after any GoogleSignIn upgrade.** If it disappears the app
degrades to signing out offline, not to a crash.

## CloudSession: never reuse a dead connection

Both drive services talk through `CloudSession`, never `URLSession.shared`.
URLSession pools connections per host and keeps handing new requests to one
that has died without being torn down. From a phone's own log (2026-09-29, a
hotspot flapping between Wi-Fi and cellular): one dead QUIC connection timed
out an upload, stalled the next for two minutes, and made every album sync
after it wait out the full 60 seconds, which left the page's loaders spinning.
On a timeout or a lost connection, `CloudSession` retires the whole session and
the next request opens a fresh one. It never retries anything itself: whether a
request can be sent again is the caller's decision. It has `URLSession`'s method
names, so a service swaps the type and no call site changes.

Downloads have a shorter fuse: `CloudSession.download` caps the request's
timeout at `downloadStallTimeout` (20 s), so a file that stops arriving fails as
`.timedOut` — retiring the session — in a third of URLSession's minute. That
was a minute of silence at a track boundary before anything said why. It bounds
the silence, not the length: a slow download that keeps arriving runs to the
end. Being on the request, it carries through OneDrive's `/content` redirect to
its CDN. Both were checked against a stalling local server (2026-10-04). It
applies to every `downloadFile`, including export and edit mode's downloads.

## Drive uploads are resumable

`GoogleDriveService.createFile` uses Google's resumable protocol for every file
of every size. Don't go back to `uploadType=multipart`: it's one request, and
one dropped connection loses the whole file. The loop opens an upload session,
sends everything from a known offset in one `PUT`, and on a transient failure
(timeouts, a lost or missing connection, 5xx, 429) backs off 1, 2, 4, 8 s, asks
the session how much arrived (`Content-Range: bytes */total`, answered with 308
and a `Range` header), and sends the rest over a fresh connection. It gives up
after five tries in a row without the session confirming more bytes, and starts
over if Google forgets the session (404/410). Verified byte-identical, by size
and MD5, after killing a 24.7 MB upload part-way.

Progress comes from a per-task `URLSessionTaskDelegate`
(`createFile(…onProgress:)`). OneDrive's uploads go through `authorizedRequest`,
which has no progress hook, so they report once per file, and they don't resume.

## Background transfers

Album transfers (duplicate / save-to-device) run through `TransferService` —
serial, because two uploads to one account fight for the same rate limit.
Progress for those *and* for offline downloads
(`AudioCacheService.albumCacheProgress`) lives on the service, not the view, and
both draw through one `ActivityRing` placed in **both** the library's and an
album's toolbar. That second placement is the whole point: the work always
outlived the screen (unstructured `Task`s), but the ring used to exist only in
the album's toolbar, so leaving made a running job look stopped. Export is
deliberately still modal — it ends in a share sheet.

**Adding tracks is a job too** (`.addTracks`, `TransferService+AddTracks.swift`),
so + never becomes a spinner: the ring sits beside Save in edit mode, beside the
ellipsis after saving, and in the library once you leave. The rules:

- The job never touches page state; the page that started it may be gone. A
  finished track is posted as `.albumTrackAdded`, and whichever album page is up
  adopts it (into the edit copy mid-edit, otherwise by rebuilding the list).
- Failures wait in `transfers.failures[albumId]` and show the next time that
  album is on screen.
- `.addTracks` never drops a repeat: each pick is different files, so they queue.
- An add can land while a sync is listing the folder. `syncFromDrive` only
  removes tracks it knew *before* the listing, and reads the store, not just the
  relationship, before inserting, so no track is added twice.
  `Album.addUploadedTrack` checks for the track first for the same reason.
- **Any album can add from either cloud** (2026-12-10, at the user's ask): edit
  mode's "Add Tracks" always lists iPhone, Google Drive and OneDrive, with the
  library selector's 3D marks (`MenuIcon.slabMark`, `provider.menuIcon`). From
  the album's own drive it's a server-side `copyFile`; from the other, the file
  comes down through the phone (`downloadFileData`) and goes up into the album's
  folder (`createFile`, with progress), as a file from the iPhone does.
  **One that's been played here doesn't come down**: `bytes(of:from:cache:)`
  takes it off the cache (`AudioCacheService.cachedDownload`, which looks in
  every account's cache, takes only `<fileId>.<ext>` — never a transcoded
  sibling — and only at the size the drive reports now, so a part-written or
  since-replaced copy downloads fresh). A local album's add uses it too.
  `[AddTracks]` (DEBUG) says which way each file came.
- **A cloud without a session signs in on the spot, without leaving the
  library** — `CloudAuthCoordinator.connect(_:)`. Every interactive sign-in
  ends by making its account active (a library flip), so `connect` pins the
  viewed account back. Both services register-and-activate as their last step
  before returning, with no suspension in between, so the flip never draws.
  Use it, not `signIn*`/`addAccount`, wherever a sign-in is only to *reach* a
  cloud's files. A Google sign-in without Drive raises the Drive-access card
  instead; a failure shows "Couldn't Sign In"; a cancel says nothing.

## A removed album keeps what the phone has

Drive lists a folder that's gone — deleted, or no longer shared — as **empty**,
not as an error. `syncFromDrive` reads an empty listing as "every track was
deleted upstream", so opening a removed album used to delete every track with
its download, then sync the cover to none and delete the cached image too.
That's what a removed album looked like (2026-12-02): no tracks, no cover.

So the sync asks for the folder before it lists anything. Gone is
`CloudDriveService.isGone(error)` — Drive's 404, Graph's 403/404/410 — or
`trashed` on Drive's answer. Gone stops the sync with nothing deleted.
**Offline is never gone**: any other failure carries on as before. Keep
the gone check ahead of the listing, or the purge comes back.

When at least one track has a download, the page offers to keep them
(`AlbumDetailView+KeepCopy.swift`): Google Drive, OneDrive or the Local Library;
for a cloud, which account when it has more than one, then which folder, in
"Duplicate to…"'s own picker (`ChooseDriveFolderSheet`, Starred included). The
offer is a centred alert, not an action sheet, by request, and comes up every
time the album is opened until it's kept or discarded. An alert can't be tapped
away, so Not Now does that. Keeping is a `.keepCopy` job
(`TransferService+KeepCopy.swift`):

- **All or nothing.** The downloads are the only copy left. A track that won't
  upload sends the partial folder to the trash and leaves the album untouched.
- **The removed album becomes the copy** (`adopt`), instead of a new album
  being added and the old one deleted. Its page may be on screen, and deleting
  a model a view shows traps. Becoming the copy also keeps the waveforms, the
  lengths, the hidden tracks, and its place in the library when the copy stays
  in that library. The downloads *move* to the new ids (`moveCachedFiles`), so
  the copy plays offline straight away.
- **The picker browses the cloud's in-use account**, so a copy for another
  account switches to it before the picker opens
  (`switchAccount(thenChooseFolderFor:…)`). The switch rebuilds the screen and
  the album's page goes with it, so the request waits in
  `transfers.keepCopyAwaitingFolder` and `ContentView` puts the picker up over
  the library the copy will land in. A switch that doesn't go through changes
  nothing: the page comes back and offers again. The in-use account's case
  stays on the page, as Duplicate to… does.
- **Read everything up front** (`KeepCopySource`, read when the account is
  chosen). The audio and artwork caches belong to the active account, and
  after a switch they answer for the new one. So the job reaches the old files
  only by paths read before the switch, through the `inAccount:` helpers.
- A failure is reported on the removed album's page. After an account switch,
  that page is in the other account's library. The offer holds off while
  that failure's alert is up.

**Discard Album** (red, in the offer) removes the album the way the library
does, downloads and cover included. The page pops itself, and only from its
`onDisappear` posts `.removedAlbumDiscarded`. `LibraryView` then runs its own
`removeAlbum`, which also drops a sort's undo still holding the album, and only
once no route in `libraryPath` holds it. Deleting the album while its page is
still sliding out traps.

Checked by building only. It hasn't been run against a real removed folder.
