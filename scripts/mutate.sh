#!/usr/bin/env bash
set -euo pipefail

# Fast, zero-dependency, parallel mutation testing runner for PicoSpot's core logic.
# Uses persistent isolated worker workspaces under `app/.build/mutate-workers/` so:
#   - the working tree (`app/Sources`, `app/Tests`) is never mutated,
#   - incremental SwiftPM build artifacts are reused across runs (and CI cache),
#   - mutants run in parallel across worker pools with targeted `--filter` runs
#     (falling back to the full test suite only if a targeted filter passes).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/app"
WORKERS_ROOT="$APP_DIR/.build/mutate-workers"

echo "=== PicoSpot Mutation Testing ==="

echo "Running baseline swift test..."
if [[ "${SWIFTPM_DISABLE_SANDBOX:-0}" == "1" ]]; then
    (cd "$APP_DIR" && swift test --disable-sandbox --quiet) || {
        echo "[ERROR] Baseline tests failed before mutation testing!"
        exit 1
    }
else
    (cd "$APP_DIR" && swift test --quiet) || {
        echo "[ERROR] Baseline tests failed before mutation testing!"
        exit 1
    }
fi

python3 - "$APP_DIR" "$WORKERS_ROOT" "${SWIFTPM_DISABLE_SANDBOX:-0}" <<'EOF'
import concurrent.futures
import os
import shutil
import subprocess
import sys
import time
from collections import defaultdict

app_dir = sys.argv[1]
workers_root = sys.argv[2]
disable_sandbox = sys.argv[3] == "1"
swift_flags = ["--disable-sandbox"] if disable_sandbox else []

# (name, rel_path, target, replacement, test_filter)
# Targeted mutations covering critical protocol, API, auth, and model invariants.
# Each mutant runs its targeted test filter first; if it unexpectedly passes, it
# falls back to the full test suite before reporting SURVIVED.
MUTANTS = [
    (
        "Soloist: drop options_changed handler",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        'case "options_changed":',
        'case "options_changed_MUTATED":',
        "EngineBridgeLifecycleTests|EngineBridgeIntegrationTests",
    ),
    (
        "Soloist: default missing playback_changed position to 0",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        'let posMs = uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"])',
        'let posMs: UInt32? = uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"]) ?? 0',
        "EngineBridgeLifecycleTests|EngineBridgeIntegrationTests",
    ),
    (
        "Soloist: invert auth_state logged_in flag",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "loggedIn = flag",
        "loggedIn = !flag",
        "EngineBridgeLifecycleTests",
    ),
    (
        "Soloist: break volume clamping upper bound",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "let clamped = max(0, min(100, percent))",
        "let clamped = max(0, min(90, percent))",
        "EngineBridgeLifecycleTests",
    ),
    (
        "EngineBridge: disable .device_id fallback",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "if deviceID == nil || deviceID?.isEmpty == true {",
        "if false {",
        "EngineBridgeIntegrationTests",
    ),
    (
        "EngineBridge: disable stale soloist.pid cleanup",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "Self.terminateStaleSoloistIfNeeded(dataDir: configuration.dataDir)",
        "// MUTATED: skipped stale soloist cleanup",
        "EngineBridgeIntegrationTests/staleSoloistProcessIsTerminatedBeforeLaunch",
    ),
    (
        "WebAPI: violate 2026 search limit=10 cap",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "limit", value: "10")',
        'URLQueryItem(name: "limit", value: "20")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        "WebAPI: violate 2026 artist albums limit=10 cap",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "include_groups", value: "album,single"),\n            // 2026 Web API rejects limits above 10 on artist albums with HTTP 400 "Invalid limit".\n            URLQueryItem(name: "limit", value: "10"),',
        'URLQueryItem(name: "include_groups", value: "album,single"),\n            URLQueryItem(name: "limit", value: "20"),',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        "WebAPI: revert library contains to deprecated /me/tracks/contains",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'baseURL.appendingPathComponent("v1/me/library/contains")',
        'baseURL.appendingPathComponent("v1/me/tracks/contains")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        "WebAPI: revert library mutation to deprecated /me/tracks",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'baseURL.appendingPathComponent("v1/me/library")',
        'baseURL.appendingPathComponent("v1/me/tracks")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        "WebAPI: break 401 single-retry guard",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "case 401 where !didRefresh:",
        "case 401 where didRefresh:",
        "SpotifyWebAPIClientRetryTests",
    ),
    (
        "WebAPI: disable 429 fast-fail for long Retry-After",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "if rateLimitAttempts < 2, delay <= 5 {",
        "if rateLimitAttempts < 2, delay <= 120 {",
        "SpotifyWebAPIClientRetryTests/rateLimited429WithLongRetryAfterFailsFast",
    ),
    (
        "WebAPI: drop playlist from search types",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "type", value: "track,album,artist,playlist")',
        'URLQueryItem(name: "type", value: "track,album,artist")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        "WebAPI: dump raw JSON instead of friendly error.message",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "let detail = Self.friendlyErrorDetail(from: body)",
        "let detail = body",
        "SpotifyWebAPIClientRetryTests",
    ),
    (
        "Models: drop 2026 playlist items.total decoding",
        "Sources/PicoSpot/API/SpotifyModels.swift",
        "if let items = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .items) {",
        "if false, let items = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .items) {",
        "SpotifyModelsTests",
    ),
    (
        "OAuth: break token expiry leeway boundary (<= -> <)",
        "Sources/PicoSpot/Auth/OAuthPKCEClient.swift",
        "return expiresAt.timeIntervalSince(now) <= leeway",
        "return expiresAt.timeIntervalSince(now) < leeway",
        "OAuthTokenExpiryTests",
    ),
    (
        "OAuth: break PKCE S256 base64url padding strip",
        "Sources/PicoSpot/Auth/OAuthPKCEClient.swift",
        '.replacingOccurrences(of: "=", with: "")',
        '.replacingOccurrences(of: "=", with: "=")',
        "PKCETests",
    ),
    (
        "Popover: reset position to 0 when playback_changed omits position",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "        if let positionMs {\n            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)",
        "        currentPositionMs = positionMs ?? 0\n        if let positionMs {\n            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)",
        "PopoverBehaviorTests/playbackChangedWithNilPositionPreservesCurrentPosition",
    ),
    (
        "Popover: regress Spacebar play/pause when search is empty",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "if isEditingSearch && !searchField.stringValue.isEmpty {",
        "if isEditingSearch {",
        "PopoverBehaviorTests/spacebarPlaysWhenSearchIsEmptyEvenWithSearchFocusedAndTypesSpaceWhenQueryExists",
    ),
    (
        "Popover: drop library location preservation on popover close during search",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "resetBrowsingTasks(keepLocation: true)",
        "resetBrowsingTasks(keepLocation: !isSearching)",
        "PopoverBehaviorTests/closingPopoverDuringSearchPurgesSearchButKeepsLikedLibraryDestination",
    ),
    (
        "Popover: drop scroll-to-top reset when selecting first row",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "tableView.scrollRowToVisible(0)",
        "// MUTATED: skip scroll reset",
        "PopoverBehaviorTests/selectedFirstRowResetsScrollToTopAcrossListViewChanges",
    ),
    (
        "Popover: skip optimistic loading state on track activation",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "nowPlaying.setPlaybackState(.loading)",
        "// MUTATED: skip optimistic loading",
        "PopoverBehaviorTests/activatingTrackShowsImmediateLoadingState",
    ),
    (
        "Popover: leave optimistic loading state stuck after failed playback",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "let onFailure: () -> Void = { [weak self] in\n            self?.revertOptimisticPlaybackState()\n        }",
        "let onFailure: () -> Void = {}",
        "PopoverBehaviorTests/failedTrackActivationRestoresPreviousPlaybackState",
    ),
    (
        "Popover: allow slow liked songs to overwrite opened playlist",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == .liked {",
        "if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.libraryDestination == .liked {",
        "PopoverBehaviorTests/slowLikedSongsDoesNotOverwritePlaylistOpenedFromSearch",
    ),
    (
        "Popover: show device transfer banner while popover is closed",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "guard !Task.isCancelled, let self, self.isPopoverVisible else { return }\n                self.showInfo(\"Switched to \\(device.name)\", autoDismissSeconds: 1.8)",
        "guard !Task.isCancelled, let self else { return }\n                self.showInfo(\"Switched to \\(device.name)\", autoDismissSeconds: 1.8)",
        "PopoverBehaviorTests/deviceTransferWhilePopoverClosedDoesNotShowBanner",
    ),
    (
        "Popover: skip liked-state rollback when non-current like fails",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "controller?.revertLikedState(uri: track.uri, intendedSaved: true)",
        "// MUTATED: skip rollback",
        "PopoverBehaviorTests/failedLikeActionOnNonCurrentTrackRollsBackOptimisticState",
    ),
    (
        "Popover: skip progress catch-up when reopening popover",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "        installKeyMonitor()\n        advanceProgressToNow()",
        "        installKeyMonitor()\n        // MUTATED: skip progress catch-up",
        "PopoverBehaviorTests/hiddenProgressCatchesUpAndClampsToDuration",
    ),
]


def sync_file(src: str, dst: str) -> None:
    src_bytes = open(src, "rb").read()
    if os.path.exists(dst):
        try:
            if open(dst, "rb").read() == src_bytes:
                return
        except OSError:
            pass
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    with open(dst, "wb") as f:
        f.write(src_bytes)


def sync_tree(src_root: str, dst_root: str) -> None:
    os.makedirs(dst_root, exist_ok=True)
    sync_file(os.path.join(src_root, "Package.swift"), os.path.join(dst_root, "Package.swift"))
    for subdir in ("Sources", "Tests"):
        src_sub = os.path.join(src_root, subdir)
        dst_sub = os.path.join(dst_root, subdir)
        expected_rel_files = set()
        for dirpath, _, filenames in os.walk(src_sub):
            rel_dir = os.path.relpath(dirpath, src_sub)
            for fn in filenames:
                if fn == ".DS_Store":
                    continue
                rel_file = fn if rel_dir == "." else os.path.join(rel_dir, fn)
                expected_rel_files.add(rel_file)
                sync_file(os.path.join(dirpath, fn), os.path.join(dst_sub, rel_file))
        if os.path.isdir(dst_sub):
            for dirpath, _, filenames in os.walk(dst_sub):
                rel_dir = os.path.relpath(dirpath, dst_sub)
                for fn in filenames:
                    rel_file = fn if rel_dir == "." else os.path.join(rel_dir, fn)
                    if rel_file not in expected_rel_files:
                        os.remove(os.path.join(dirpath, fn))


# Validate all mutant targets upfront before spinning up workers.
originals = {}
for idx, (name, rel_path, target, replacement, _flt) in enumerate(MUTANTS, 1):
    if rel_path not in originals:
        originals[rel_path] = open(os.path.join(app_dir, rel_path), "r", encoding="utf-8").read()
    if target not in originals[rel_path]:
        print(f"[{idx:02d}/{len(MUTANTS)}] [ERROR] Target not found in {rel_path}: {name}")
        sys.exit(2)

cpu_count = os.cpu_count() or 2
default_workers = max(1, min(cpu_count, 4))
num_workers = int(os.environ.get("MUTATE_WORKERS", str(default_workers)))
num_workers = max(1, min(num_workers, len(MUTANTS)))

t_start = time.monotonic()
print(f"Preparing {num_workers} persistent worker(s) in {workers_root}...")
worker_dirs = [os.path.join(workers_root, f"w{i}") for i in range(num_workers)]
for wdir in worker_dirs:
    sync_tree(app_dir, wdir)


def warm_build(wdir: str) -> int:
    res = subprocess.run(
        ["swift", "build", "--build-tests", *swift_flags],
        cwd=wdir,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
    )
    if res.returncode != 0:
        print(f"[ERROR] Worker warm build failed in {wdir}:\n{res.stderr}", file=sys.stderr)
    return res.returncode


with concurrent.futures.ThreadPoolExecutor(max_workers=num_workers) as pool:
    rc_list = list(pool.map(warm_build, worker_dirs))
    if any(rc != 0 for rc in rc_list):
        sys.exit(1)

# Group mutants by file so a worker recompiles only 1 file between consecutive mutants
# instead of recompiling both the restored previous file and the newly mutated file.
by_file = defaultdict(list)
for idx, m in enumerate(MUTANTS, 1):
    by_file[m[1]].append((idx, m))

# Balance file chunks across workers (largest files first, splitting large files across workers).
worker_buckets = [[] for _ in range(num_workers)]
ordered_items = []
for rel_path, items in sorted(by_file.items(), key=lambda kv: -len(kv[1])):
    ordered_items.extend(items)

# Contiguous slicing keeps mutants for the same file together on the same worker.
chunk_size = (len(ordered_items) + num_workers - 1) // num_workers
for i in range(num_workers):
    worker_buckets[i] = ordered_items[i * chunk_size : (i + 1) * chunk_size]


def run_worker(worker_idx: int, items: list) -> list:
    wdir = worker_dirs[worker_idx]
    results = []
    dirty_rel_path = None
    try:
        for idx, (name, rel_path, target, replacement, test_filter) in items:
            if dirty_rel_path is not None and dirty_rel_path != rel_path:
                prev_full = os.path.join(wdir, dirty_rel_path)
                with open(prev_full, "w", encoding="utf-8") as f:
                    f.write(originals[dirty_rel_path])
                dirty_rel_path = None

            full_path = os.path.join(wdir, rel_path)
            mutated = originals[rel_path].replace(target, replacement, 1)
            with open(full_path, "w", encoding="utf-8") as f:
                f.write(mutated)
            dirty_rel_path = rel_path

            killed_flag = False
            timed_out = False
            cmd_filtered = ["swift", "test", *swift_flags, "--quiet", "--filter", test_filter]
            try:
                res = subprocess.run(
                    cmd_filtered,
                    cwd=wdir,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=10 if "Retry-After" in name else 20,
                )
                if res.returncode != 0:
                    killed_flag = True
                else:
                    # Safety net: verify against full suite before declaring SURVIVED.
                    res_full = subprocess.run(
                        ["swift", "test", *swift_flags, "--quiet"],
                        cwd=wdir,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        timeout=30,
                    )
                    if res_full.returncode != 0:
                        killed_flag = True
            except subprocess.TimeoutExpired:
                killed_flag = True
                timed_out = True

            results.append((idx, name, killed_flag, timed_out))
    finally:
        if dirty_rel_path is not None:
            prev_full = os.path.join(wdir, dirty_rel_path)
            with open(prev_full, "w", encoding="utf-8") as f:
                f.write(originals[dirty_rel_path])
    return results


all_results = []
with concurrent.futures.ThreadPoolExecutor(max_workers=num_workers) as pool:
    futures = [pool.submit(run_worker, i, bucket) for i, bucket in enumerate(worker_buckets) if bucket]
    for fut in concurrent.futures.as_completed(futures):
        all_results.extend(fut.result())

all_results.sort(key=lambda r: r[0])

killed = 0
survived = []
for idx, name, was_killed, timed_out in all_results:
    if was_killed:
        killed += 1
        suffix = " (timeout)" if timed_out else ""
        print(f"[{idx:02d}/{len(MUTANTS)}] KILLED   - {name}{suffix}")
    else:
        survived.append(name)
        print(f"[{idx:02d}/{len(MUTANTS)}] SURVIVED - {name}")

elapsed = time.monotonic() - t_start
score = (killed / len(MUTANTS)) * 100.0
print(f"\nMutation Score: {killed}/{len(MUTANTS)} ({score:.1f}%) in {elapsed:.1f}s ({num_workers} workers)")
if survived:
    print("Surviving mutants:")
    for s in survived:
        print(f"  - {s}")
    sys.exit(1)
EOF
