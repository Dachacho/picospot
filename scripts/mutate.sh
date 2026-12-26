#!/usr/bin/env bash
set -euo pipefail

# Lightweight, zero-dependency mutation testing runner for PicoSpot's core logic.
# Runs in an isolated temporary copy of `app/` so the working tree is never touched.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/picospot-mutate.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== PicoSpot Mutation Testing ==="
echo "Preparing isolated workspace in $TMP_DIR..."
cp -R "$ROOT_DIR/app/Package.swift" "$ROOT_DIR/app/Sources" "$ROOT_DIR/app/Tests" "$TMP_DIR/"

# Warm build & verify baseline passes before injecting mutants.
echo "Running baseline swift test..."
(cd "$TMP_DIR" && swift test --quiet) || {
    echo "[ERROR] Baseline tests failed before mutation testing!"
    exit 1
}

python3 - "$TMP_DIR" <<'EOF'
import os, subprocess, sys

tmp_dir = sys.argv[1]

# Targeted mutations covering critical protocol, API, auth, and model invariants.
MUTANTS = [
    (
        "Soloist: drop options_changed handler",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        'case "options_changed":',
        'case "options_changed_MUTATED":',
    ),
    (
        "Soloist: default missing playback_changed position to 0",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        'let posMs = uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"])',
        'let posMs: UInt32? = uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"]) ?? 0',
    ),
    (
        "Soloist: invert auth_state logged_in flag",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "loggedIn = flag",
        "loggedIn = !flag",
    ),
    (
        "Soloist: break volume clamping upper bound",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "let clamped = max(0, min(100, percent))",
        "let clamped = max(0, min(90, percent))",
    ),
    (
        "WebAPI: violate 2026 search limit=10 cap",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "limit", value: "10")',
        'URLQueryItem(name: "limit", value: "20")',
    ),
    (
        "WebAPI: revert library contains to deprecated /me/tracks/contains",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'baseURL.appendingPathComponent("v1/me/library/contains")',
        'baseURL.appendingPathComponent("v1/me/tracks/contains")',
    ),
    (
        "WebAPI: revert library mutation to deprecated /me/tracks",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'baseURL.appendingPathComponent("v1/me/library")',
        'baseURL.appendingPathComponent("v1/me/tracks")',
    ),
    (
        "WebAPI: break 401 single-retry guard",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "case 401 where !didRefresh:",
        "case 401 where didRefresh:",
    ),
    (
        "WebAPI: disable 429 fast-fail for long Retry-After",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "if rateLimitAttempts < 2, delay <= 5 {",
        "if rateLimitAttempts < 2, delay <= 120 {",
    ),
    (
        "Models: drop 2026 playlist items.total decoding",
        "Sources/PicoSpot/API/SpotifyModels.swift",
        "if let items = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .items) {",
        "if false, let items = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .items) {",
    ),
    (
        "OAuth: break token expiry leeway boundary (<= -> <)",
        "Sources/PicoSpot/Auth/OAuthPKCEClient.swift",
        "return expiresAt.timeIntervalSince(now) <= leeway",
        "return expiresAt.timeIntervalSince(now) < leeway",
    ),
    (
        "OAuth: break PKCE S256 base64url padding strip",
        "Sources/PicoSpot/Auth/OAuthPKCEClient.swift",
        '.replacingOccurrences(of: "=", with: "")',
        '.replacingOccurrences(of: "=", with: "=")',
    ),
    (
        "EngineBridge: disable .device_id fallback",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "if deviceID == nil || deviceID?.isEmpty == true {",
        "if false {",
    ),
    (
        "EngineBridge: disable stale soloist.pid cleanup",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "Self.terminateStaleSoloistIfNeeded(dataDir: configuration.dataDir)",
        "// MUTATED: skipped stale soloist cleanup",
    ),
    (
        "Popover: reset position to 0 when playback_changed omits position",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "        if let positionMs {\n            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)",
        "        currentPositionMs = positionMs ?? 0\n        if let positionMs {\n            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)",
    ),
    (
        "WebAPI: drop playlist from search types",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "type", value: "track,album,artist,playlist")',
        'URLQueryItem(name: "type", value: "track,album,artist")',
    ),
    (
        "WebAPI: dump raw JSON instead of friendly error.message",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "let detail = Self.friendlyErrorDetail(from: body)",
        "let detail = body",
    ),
    (
        "Popover: regress Spacebar play/pause when search is empty",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "if isEditingSearch && !searchField.stringValue.isEmpty {",
        "if isEditingSearch {",
    ),
    (
        "Popover: drop library location preservation on popover close during search",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "resetBrowsingTasks(keepLocation: true)",
        "resetBrowsingTasks(keepLocation: !isSearching)",
    ),
    (
        "Popover: drop scroll-to-top reset when selecting first row",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "tableView.scrollRowToVisible(0)",
        "// MUTATED: skip scroll reset",
    ),
    (
        "Popover: skip optimistic loading state on track activation",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "nowPlaying.setPlaybackState(.loading)",
        "// MUTATED: skip optimistic loading",
    ),
]

killed = 0
survived = []

for idx, (name, rel_path, target, replacement) in enumerate(MUTANTS, 1):
    full_path = os.path.join(tmp_dir, rel_path)
    original = open(full_path, "r", encoding="utf-8").read()
    if target not in original:
        print(f"[{idx:02d}/{len(MUTANTS)}] [ERROR] Target not found in {rel_path}: {name}")
        sys.exit(2)
    mutated = original.replace(target, replacement, 1)
    try:
        with open(full_path, "w", encoding="utf-8") as f:
            f.write(mutated)
        try:
            res = subprocess.run(
                ["swift", "test", "--quiet"],
                cwd=tmp_dir,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=20,
            )
            if res.returncode != 0:
                killed += 1
                print(f"[{idx:02d}/{len(MUTANTS)}] KILLED   - {name}")
            else:
                survived.append(name)
                print(f"[{idx:02d}/{len(MUTANTS)}] SURVIVED - {name}")
        except subprocess.TimeoutExpired:
            killed += 1
            print(f"[{idx:02d}/{len(MUTANTS)}] KILLED   - {name} (timeout)")
    finally:
        with open(full_path, "w", encoding="utf-8") as f:
            f.write(original)

score = (killed / len(MUTANTS)) * 100.0
print(f"\nMutation Score: {killed}/{len(MUTANTS)} ({score:.1f}%)")
if survived:
    print("Surviving mutants:")
    for s in survived:
        print(f"  - {s}")
    sys.exit(1)
EOF
