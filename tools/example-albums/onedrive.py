#!/usr/bin/env python3
"""Put the example albums into a OneDrive, for filming the app.

The OneDrive twin of `upload.py`: the same sixty albums (`albums.json`,
covers/cover-NN.jpg, songs/song-NN.m4a), each a folder named for its title
holding `cover.jpg`, an `.addit-data` with the artist and its title track,
all inside one "Addit Examples" folder in the drive's root, so they can be
added to Addit in one go.

    onedrive.py --expect NAME
        Opens Microsoft's sign-in in the browser. Sign in as the account the
        albums are for; nothing is written unless its address contains NAME.
        Asks for Files.ReadWrite (the account's own files) and User.Read (to
        check who signed in). Writes manifest-onedrive.json with what it made,
        and picks up where it left off if run again after a failure.

    onedrive.py --expect NAME --undo
        Deletes the "Addit Examples" folder it made, which puts it, and
        everything in it, in the OneDrive recycle bin.

Signs in with Addit's own Azure registration (Constants.microsoftClientID),
which needs `http://localhost` as a redirect URI under Authentication >
Mobile and desktop applications (exactly that: personal accounts match
it port and all, so the script listens on port 80): the app's own redirect is a custom scheme
the Mac can't receive. Standard library only. Development only; nothing here
ships.
"""
import base64, hashlib, http.server, json, os, secrets, sys, time
import urllib.error, urllib.parse, urllib.request, webbrowser

HERE = os.path.dirname(os.path.abspath(__file__))
CLIENT_ID = "a6388f0b-72f0-419a-912e-e55205dfbecb"  # Constants.microsoftClientID
AUTHORITY = "https://login.microsoftonline.com/consumers/oauth2/v2.0"
SCOPE = "Files.ReadWrite User.Read"
GRAPH = "https://graph.microsoft.com/v1.0"
PARENT_NAME = "Addit Examples"
MANIFEST = os.path.join(HERE, "manifest-onedrive.json")


def consent(hint):
    """Loopback redirect + PKCE, the desktop flow."""
    got = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            # Bound on every interface (below); only this Mac may answer.
            if self.client_address[0] not in ("127.0.0.1", "::1"):
                self.send_response(403)
                self.end_headers()
                return
            got.update(urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query))
            self.send_response(200)
            self.send_header("content-type", "text/plain")
            self.end_headers()
            self.wfile.write(b"Signed in. You can close this tab.")

        def log_message(self, *a):
            pass

    # Personal accounts want the registered `http://localhost` exactly, port
    # and all: a random port passes the first check and fails after sign-in
    # (seen 2026-11-19). So port 80, which macOS lets a user bind only on
    # every interface, not on loopback alone; the handler turns away anything
    # that isn't this Mac, and a code is worthless without the PKCE verifier.
    try:
        server = http.server.HTTPServer(("0.0.0.0", 80), Handler)
        redirect = "http://localhost"
    except OSError:
        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        redirect = f"http://localhost:{server.server_port}"
        print(f"Port 80 is taken; trying {redirect}, which only works if it's registered too.")
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(16)
    params = {
        "client_id": CLIENT_ID, "redirect_uri": redirect, "response_type": "code",
        "scope": SCOPE, "code_challenge": challenge, "code_challenge_method": "S256",
        "state": state, "prompt": "select_account",
    }
    if "@" in hint:
        params["login_hint"] = hint
    print("Opening Microsoft sign-in in your browser…")
    webbrowser.open(f"{AUTHORITY}/authorize?" + urllib.parse.urlencode(params))
    while "code" not in got and "error" not in got:
        server.handle_request()
    if got.get("state", [""])[0] != state or "code" not in got:
        reason = got.get("error_description", got.get("error", ["state mismatch"]))[0]
        sys.exit(f"Sign-in didn't complete: {reason}")
    req = urllib.request.Request(f"{AUTHORITY}/token", urllib.parse.urlencode({
        "client_id": CLIENT_ID, "scope": SCOPE, "code": got["code"][0],
        "code_verifier": verifier, "redirect_uri": redirect, "grant_type": "authorization_code",
    }).encode())
    try:
        with urllib.request.urlopen(req) as r:
            return json.load(r)["access_token"]
    except urllib.error.HTTPError as e:
        sys.exit(f"Token exchange failed: {e.code} {e.read()[:300]!r}")


def call(token, method, url, body=None, content_type="application/json"):
    """One Graph request, retried on throttling and transient failures."""
    for attempt in range(6):
        req = urllib.request.Request(url, data=body, method=method,
                                     headers={"Authorization": f"Bearer {token}", "content-type": content_type})
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 502, 503, 504) and attempt < 5:
                time.sleep(float(e.headers.get("Retry-After") or 2 ** attempt))
                continue
            sys.exit(f"{method} {url.split('?')[0]} failed: {e.code} {e.read()[:300]!r}")
        except (urllib.error.URLError, TimeoutError) as e:
            if attempt < 5:
                time.sleep(2 ** attempt)
                continue
            sys.exit(f"{method} {url.split('?')[0]} failed: {e}")


def create_folder(token, name, parent):
    where = f"{GRAPH}/me/drive/items/{parent}/children" if parent else f"{GRAPH}/me/drive/root/children"
    meta = {"name": name, "folder": {}, "@microsoft.graph.conflictBehavior": "fail"}
    return call(token, "POST", where, json.dumps(meta).encode())["id"]


def upload(token, name, parent, mime, data):
    """Simple upload: every file here is well under Graph's 250 MB limit."""
    path = urllib.parse.quote(name)
    return call(token, "PUT", f"{GRAPH}/me/drive/items/{parent}:/{path}:/content", data, mime)["id"]


def main():
    args = sys.argv[1:]
    if "--expect" not in args:
        sys.exit(__doc__)
    expect = args[args.index("--expect") + 1]

    token = consent(expect)
    me = call(token, "GET", f"{GRAPH}/me?$select=userPrincipalName,mail")
    who = me.get("userPrincipalName") or me.get("mail") or ""
    print(f"Signed in as {who}")
    if expect.lower() not in who.lower():
        sys.exit(f"Not the expected account ({expect}); nothing written.")

    made = json.load(open(MANIFEST)) if os.path.exists(MANIFEST) else None
    if made and made.get("account", "").lower() != who.lower():
        sys.exit(f"{os.path.basename(MANIFEST)} is for {made.get('account')}; move it aside first.")

    if "--undo" in args:
        if not made:
            sys.exit("Nothing to undo: no manifest.")
        call(token, "DELETE", f"{GRAPH}/me/drive/items/{made['parent']}")
        os.rename(MANIFEST, MANIFEST + ".undone")
        print(f'Moved "{PARENT_NAME}" to the recycle bin.')
        return

    albums = json.load(open(os.path.join(HERE, "albums.json")))
    if not made:
        made = {"account": who, "parent": create_folder(token, PARENT_NAME, None), "albums": []}
        json.dump(made, open(MANIFEST, "w"), indent=1)
    for i, album in enumerate(albums):
        if i < len(made["albums"]) and "song" in made["albums"][i]:
            continue
        if i == len(made["albums"]):
            made["albums"].append({"title": album["title"],
                                   "folder": create_folder(token, album["title"], made["parent"])})
            json.dump(made, open(MANIFEST, "w"), indent=1)
        entry = made["albums"][i]
        folder = entry["folder"]
        cover = open(os.path.join(HERE, "covers", f"cover-{i:02d}.jpg"), "rb").read()
        upload(token, "cover.jpg", folder, "image/jpeg", cover)
        upload(token, ".addit-data", folder, "application/json",
               json.dumps({"artist": album["artist"]}).encode())
        song = open(os.path.join(HERE, "songs", f"song-{i:02d}.m4a"), "rb").read()
        entry["song"] = upload(token, f"{album['title']}.m4a", folder, "audio/mp4", song)
        json.dump(made, open(MANIFEST, "w"), indent=1)
        print(f"  {i + 1:2d}/{len(albums)}  {album['artist']} — {album['title']}")
    print(f'Done: {len(albums)} albums in "{PARENT_NAME}".')


if __name__ == "__main__":
    main()
