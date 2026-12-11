#!/usr/bin/env python3
"""Put the example albums into a Google Drive, for filming the app.

Sixty albums, each a folder named for its title holding `cover.jpg` and an
`.addit-data` with the artist, all inside one "Addit Examples" folder so they
can be added to Addit in one go (Add existing > Select). The covers are the
Sort by Color test set (`gen.swift`, the same generator as
tools/colorsortpreview at seed 7, rendered at 1200px); the names are in
`albums.json`, in cover order. Each also gets its title track from
`songs.py` (songs/song-NN.m4a), since Addit won't add a folder with no audio.

    upload.py CLIENT.json --expect NAME
        Opens Google's consent in the browser. Sign in as the account the
        albums are for; nothing is written unless its address contains
        NAME. Asks only for drive.file, so it can touch nothing in that
        Drive but what it creates. Writes manifest.json with what it made.

    upload.py CLIENT.json --expect NAME --songs
        Puts each album's song into the folders manifest.json lists, for
        albums made before they had one. Skips any that already got theirs.

    upload.py CLIENT.json --expect NAME --undo
        Moves the "Addit Examples" folder it made to the Drive's trash.

CLIENT.json is a "Desktop app" OAuth client (the drive.file probe's works).
Standard library only. Development only; nothing here ships.
"""
import base64, hashlib, http.server, json, os, secrets, sys, uuid
import urllib.error, urllib.parse, urllib.request, webbrowser

HERE = os.path.dirname(os.path.abspath(__file__))
SCOPE = "https://www.googleapis.com/auth/drive.file"
API = "https://www.googleapis.com/drive/v3"
UPLOAD = "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id"
PARENT_NAME = "Addit Examples"
FOLDER = "application/vnd.google-apps.folder"


def consent(c, hint):
    """Loopback redirect + PKCE, the desktop flow."""
    got = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            got.update(urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query))
            self.send_response(200)
            self.send_header("content-type", "text/plain")
            self.end_headers()
            self.wfile.write(b"Signed in. You can close this tab.")

        def log_message(self, *a):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    redirect = f"http://127.0.0.1:{server.server_port}"
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(16)
    url = "https://accounts.google.com/o/oauth2/v2/auth?" + urllib.parse.urlencode({
        "client_id": c["client_id"], "redirect_uri": redirect, "response_type": "code",
        "scope": SCOPE, "code_challenge": challenge, "code_challenge_method": "S256",
        "state": state, "prompt": "select_account consent", "login_hint": hint,
    })
    print("Opening Google sign-in in your browser…")
    webbrowser.open(url)
    while "code" not in got and "error" not in got:
        server.handle_request()
    if got.get("state", [""])[0] != state or "code" not in got:
        sys.exit(f"Sign-in didn't complete: {got.get('error', ['state mismatch'])[0]}")
    req = urllib.request.Request("https://oauth2.googleapis.com/token", urllib.parse.urlencode({
        "client_id": c["client_id"], "client_secret": c.get("client_secret", ""),
        "code": got["code"][0], "code_verifier": verifier,
        "redirect_uri": redirect, "grant_type": "authorization_code",
    }).encode())
    with urllib.request.urlopen(req) as r:
        return json.load(r)["access_token"]


def call(token, method, url, body=None, content_type="application/json"):
    req = urllib.request.Request(url, data=body, method=method,
                                 headers={"Authorization": f"Bearer {token}", "content-type": content_type})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {url.split('?')[0]} failed: {e.code} {e.read()[:300]!r}")


def create_folder(token, name, parent=None, description=None):
    meta = {"name": name, "mimeType": FOLDER}
    if parent:
        meta["parents"] = [parent]
    if description:
        meta["description"] = description
    return call(token, "POST", f"{API}/files?fields=id", json.dumps(meta).encode())["id"]


def upload(token, name, parent, mime, data):
    boundary = uuid.uuid4().hex
    meta = json.dumps({"name": name, "parents": [parent]}).encode()
    body = (f"--{boundary}\r\ncontent-type: application/json; charset=UTF-8\r\n\r\n".encode() + meta
            + f"\r\n--{boundary}\r\ncontent-type: {mime}\r\n\r\n".encode() + data
            + f"\r\n--{boundary}--".encode())
    return call(token, "POST", UPLOAD, body, f"multipart/related; boundary={boundary}")["id"]


def upload_song(token, i, title, folder):
    """The album's title track, named for the album: Addit titles a track by
    its file name."""
    data = open(os.path.join(HERE, "songs", f"song-{i:02d}.m4a"), "rb").read()
    return upload(token, f"{title}.m4a", folder, "audio/mp4", data)


def main():
    args = sys.argv[1:]
    if not args or args[0].startswith("-"):
        sys.exit(__doc__)
    c = json.load(open(args[0]))
    c = c.get("installed") or c.get("web")
    if "--expect" not in args:
        sys.exit(__doc__)
    expect = args[args.index("--expect") + 1]
    manifest_path = os.path.join(HERE, "manifest.json")

    token = consent(c, f"{expect}@gmail.com" if "@" not in expect else expect)
    who = call(token, "GET", f"{API}/about?fields=user(emailAddress)")["user"]["emailAddress"]
    print(f"Signed in as {who}")
    if expect not in who:
        sys.exit(f"Not the expected account ({expect}); nothing written.")

    if "--undo" in args:
        made = json.load(open(manifest_path))
        call(token, "PATCH", f"{API}/files/{made['parent']}?fields=id", json.dumps({"trashed": True}).encode())
        print(f'Moved "{PARENT_NAME}" to the trash.')
        return

    albums = json.load(open(os.path.join(HERE, "albums.json")))
    if "--songs" in args:
        made = json.load(open(manifest_path))
        for i, entry in enumerate(made["albums"]):
            if "song" not in entry:
                entry["song"] = upload_song(token, i, entry["title"], entry["folder"])
                json.dump(made, open(manifest_path, "w"), indent=1)
            print(f"  {i + 1:2d}/{len(made['albums'])}  {entry['title']}")
        print(f'Done: a song in each of {len(made["albums"])} albums.')
        return

    parent = create_folder(token, PARENT_NAME)
    made = {"account": who, "parent": parent, "albums": []}
    for i, album in enumerate(albums):
        folder = create_folder(token, album["title"], parent, album.get("description"))
        cover = open(os.path.join(HERE, "covers", f"cover-{i:02d}.jpg"), "rb").read()
        upload(token, "cover.jpg", folder, "image/jpeg", cover)
        upload(token, ".addit-data", folder, "application/json",
               json.dumps({"artist": album["artist"]}).encode())
        song = upload_song(token, i, album["title"], folder)
        made["albums"].append({"title": album["title"], "folder": folder, "song": song})
        json.dump(made, open(manifest_path, "w"), indent=1)
        print(f"  {i + 1:2d}/{len(albums)}  {album['artist']} — {album['title']}")
    print(f'Done: {len(albums)} albums in "{PARENT_NAME}".')


if __name__ == "__main__":
    main()
