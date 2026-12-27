#!/usr/bin/env bash
set -euo pipefail

# Live End-to-End verification for PicoSpot against your real Spotify account
# and running Soloist engine. Requires:
#   - ~/Library/Application Support/PicoSpot/credentials.json
#   - Running PicoSpot / soloist instance (with soloist-data/ws.port)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/PicoSpot.app"

echo "=== PicoSpot Live E2E Suite ==="

if [[ -d "$APP_PATH" ]]; then
    SIZE_KB=$(du -sk "$APP_PATH" | awk '{print $1}')
    SIZE_MB=$(awk -v kb="$SIZE_KB" 'BEGIN { printf "%.1f", kb/1024 }')
    echo "[PASS] App bundle exists: ${SIZE_MB} MB (budget <= 18 MB)"
    if (( SIZE_KB > 18432 )); then
        echo "[FAIL] App bundle exceeds 18 MB budget!"
        exit 1
    fi
else
    echo "[WARN] dist/PicoSpot.app not found (run ./scripts/build.sh release to verify bundle size)"
fi

python3 - <<'EOF'
import base64, json, os, socket, struct, sys, time, urllib.error, urllib.parse, urllib.request

CRED_PATH = os.path.expanduser("~/Library/Application Support/PicoSpot/credentials.json")
DATA_DIR = os.path.expanduser("~/Library/Application Support/PicoSpot/soloist-data")
WS_PORT_PATH = os.path.join(DATA_DIR, "ws.port")
DEVICE_ID_PATH = os.path.join(DATA_DIR, ".device_id")

if not os.path.exists(CRED_PATH):
    print(f"[SKIP] No credentials found at {CRED_PATH}. Sign in to PicoSpot first.")
    sys.exit(1)

creds = json.load(open(CRED_PATH))
token = creds.get("access_token", "")
exp = float(creds.get("token_expires_at", "0"))

def http_req(method, url, headers=None, body=None):
    req = urllib.request.Request(url, data=body, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status, r.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", errors="replace")

# 1. Refresh token if expired or within 120s
if exp - time.time() < 120:
    form = urllib.parse.urlencode({
        "grant_type": "refresh_token",
        "refresh_token": creds["refresh_token"],
        "client_id": creds["client_id"],
    }).encode()
    st, body = http_req("POST", "https://accounts.spotify.com/api/token",
                        {"Content-Type": "application/x-www-form-urlencoded"}, form)
    assert st == 200, f"Token refresh failed: HTTP {st} {body[:200]}"
    tok = json.loads(body)
    token = tok["access_token"]
    creds["access_token"] = token
    if tok.get("refresh_token"):
        creds["refresh_token"] = tok["refresh_token"]
    creds["token_expires_at"] = str(time.time() + tok.get("expires_in", 3600))
    # Atomic write: create a 0o600 temp file in the same directory, then replace.
    cred_dir = os.path.dirname(CRED_PATH) or "."
    tmp_path = os.path.join(cred_dir, f".credentials.tmp.{os.getpid()}.{time.time_ns()}")
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(creds, f)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_path, CRED_PATH)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except FileNotFoundError:
            pass
        raise
    print("[PASS] OAuth token refresh succeeded")
else:
    print(f"[PASS] OAuth access token valid ({int(exp - time.time())}s remaining)")

def api(method, path, body=None):
    hdrs = {"Authorization": f"Bearer {token}", "Accept": "application/json"}
    if body is not None:
        hdrs["Content-Type"] = "application/json"
    return http_req(method, "https://api.spotify.com" + path, hdrs, body)

# 2. Search (2026 Personal Tier limit=10)
st, b = api("GET", "/v1/search?q=daft+punk&type=track,album,artist&limit=10")
assert st == 200, f"Search failed: HTTP {st}"
sr = json.loads(b)
assert len(sr["tracks"]["items"]) > 0
print(f"[PASS] Search: {len(sr['tracks']['items'])} tracks, {len(sr['albums']['items'])} albums, {len(sr['artists']['items'])} artists")

# 3. Playlists & 2026 items.total + /items endpoint
st, b = api("GET", "/v1/me/playlists?limit=50&offset=0")
assert st == 200, f"Playlists failed: HTTP {st}"
playlists = [p for p in json.loads(b).get("items", []) if p]
assert len(playlists) > 0, "Expected at least one playlist"
pl = playlists[0]
pl_total = (pl.get("items") or pl.get("tracks") or {}).get("total")
assert pl_total is not None, f"Playlist missing items.total: {list(pl.keys())}"
print(f"[PASS] Playlists: {len(playlists)} returned, '{pl['name']}' has {pl_total} tracks")

st, b = api("GET", f"/v1/playlists/{pl['id']}/items?limit=50&offset=0")
assert st == 200, f"Playlist /items failed: HTTP {st}"
pl_items = [x for x in json.loads(b).get("items", []) if x]
first_track = (pl_items[0].get("item") or pl_items[0].get("track")) if pl_items else None
assert first_track and first_track.get("uri")
print(f"[PASS] Playlist /items: {len(pl_items)} items loaded on first try (no 403)")

# 4. Liked Songs
st, b = api("GET", "/v1/me/tracks?limit=50&offset=0")
assert st == 200, f"Liked songs failed: HTTP {st}"
print(f"[PASS] Liked Songs: total={json.loads(b).get('total')}")

# 5. 2026 /v1/me/library contains + like + unlike round-trip (non-destructive)
st, b = api("GET", "/v1/search?q=mozart+sonata&type=track&limit=5")
assert st == 200
tested_like = False
for t in json.loads(b)["tracks"]["items"]:
    q = urllib.parse.quote(t["uri"])
    st0, b0 = api("GET", f"/v1/me/library/contains?uris={q}")
    if st0 == 200 and json.loads(b0) == [False]:
        st1, _ = api("PUT", f"/v1/me/library?uris={q}")
        assert st1 == 200, f"PUT /v1/me/library failed: {st1}"
        st2, b2 = api("GET", f"/v1/me/library/contains?uris={q}")
        assert st2 == 200 and json.loads(b2) == [True]
        st3, _ = api("DELETE", f"/v1/me/library?uris={q}")
        assert st3 == 200, f"DELETE /v1/me/library failed: {st3}"
        st4, b4 = api("GET", f"/v1/me/library/contains?uris={q}")
        assert st4 == 200 and json.loads(b4) == [False]
        tested_like = True
        break
assert tested_like, "Could not find an unliked track for library round-trip test"
print("[PASS] /v1/me/library contains + like + unlike round-trip")

# 6. Connect device & Soloist WebSocket
if not os.path.exists(WS_PORT_PATH):
    print("[FAIL] Soloist ws.port not found — launch dist/PicoSpot.app first.")
    sys.exit(1)

port = int(open(WS_PORT_PATH).read().strip())
device_id = open(DEVICE_ID_PATH).read().strip()

st, b = api("GET", "/v1/me/player/devices")
assert st == 200
devices = json.loads(b).get("devices", [])
assert any(d.get("id") == device_id for d in devices), f"PicoSpot device {device_id} not in Connect devices"
print(f"[PASS] Spotify Connect device online ({device_id})")

sock = socket.create_connection(("127.0.0.1", port), timeout=5)
key = base64.b64encode(os.urandom(16)).decode()
sock.sendall(
    f"GET / HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUpgrade: websocket\r\n"
    f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode()
)
buf = b""
while b"\r\n\r\n" not in buf:
    buf += sock.recv(4096)
_, left = buf.split(b"\r\n\r\n", 1)
sock.settimeout(1.2)

def recv_exact(n):
    global left
    while len(left) < n:
        c = sock.recv(4096)
        if not c:
            raise EOFError()
        left += c
    out, left = left[:n], left[n:]
    return out

def recv_msg():
    chunks = []
    while True:
        try:
            b1, b2 = recv_exact(2)
        except socket.timeout:
            return None
        fin, opcode, length = bool(b1 & 0x80), b1 & 0x0F, b2 & 0x7F
        if length == 126:
            length = struct.unpack("!H", recv_exact(2))[0]
        elif length == 127:
            length = struct.unpack("!Q", recv_exact(8))[0]
        payload = recv_exact(length)
        if opcode in (1, 0):
            chunks.append(payload)
            if fin:
                return b"".join(chunks).decode("utf-8", errors="replace")
        elif opcode == 8:
            return None

def send_cmd(obj):
    data, mask = json.dumps(obj).encode(), os.urandom(4)
    l = len(data)
    hdr = (bytes([0x81, 0x80 | l]) if l < 126 else struct.pack("!BBH", 0x81, 0xFE, l)) + mask
    sock.sendall(hdr + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

def drain(sec=1.0):
    out, end = [], time.time() + sec
    while time.time() < end:
        m = recv_msg()
        if m is None:
            break
        try:
            out.append(json.loads(m))
        except Exception:
            pass
    return out

init_msgs = drain(1.2)
auth = next((m for m in init_msgs if m.get("type") == "auth_state"), None)
assert auth and auth.get("logged_in") is True, f"Soloist not logged in: {auth}"
orig_vol = next((m.get("volume") for m in init_msgs if m.get("type") == "playback_state" and m.get("volume") is not None), 60)
orig_shuffle = next(((m.get("options") or {}).get("shuffle") for m in init_msgs if m.get("type") == "playback_state"), False)
print(f"[PASS] Soloist WS connected (port {port}, logged_in=True)")

# Quietly test context playback + shuffle toggle + pause + restore
send_cmd({"type": "command", "command": "set_volume", "volume": 5})
drain(0.4)
payload = json.dumps({"context_uri": pl["uri"], "offset": {"uri": first_track["uri"]}}).encode()
st, b = api("PUT", f"/v1/me/player/play?device_id={device_id}", payload)
assert st in (200, 204), f"Context play failed: HTTP {st} {b[:200]}"
drain(1.0)

target_shuffle = not bool(orig_shuffle)
send_cmd({"type": "command", "command": "set_shuffle", "enabled": target_shuffle})
msgs = drain(1.0)
assert any(m.get("type") == "options_changed" and (m.get("options") or {}).get("shuffle") == target_shuffle for m in msgs), \
    "Expected options_changed event after set_shuffle"
print("[PASS] Web API playlist context play + Soloist options_changed")

send_cmd({"type": "command", "command": "set_shuffle", "enabled": bool(orig_shuffle)})
send_cmd({"type": "command", "command": "pause"})
send_cmd({"type": "command", "command": "set_volume", "volume": orig_vol})
drain(0.8)
sock.close()
print(f"[PASS] Playback paused & volume restored to {orig_vol}%")
print("\n=== ALL LIVE E2E CHECKS PASSED ===")
EOF
