#!/usr/bin/env bash
set -euo pipefail

# Mutant Schemata runner for PicoSpot's core invariants.
# Compiles ALL mutants into ONE isolated build under `app/.build/mutate-schemata/`,
# each gated by `PICOSPOT_MUTANT=<id>`, then executes all mutants in parallel via
# `swift test --skip-build --filter <targeted_test>` (with automatic full-suite
# fallback before reporting SURVIVED).
#
# Guarantees:
#   - Working tree (`app/Sources`, `app/Tests`) is never modified.
#   - Baseline tests are verified on the schemata binary with `PICOSPOT_MUTANT` unset.
#   - Every mutant runs in its own isolated OS process with only its branch active.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/app"
SCHEMATA_DIR="$APP_DIR/.build/mutate-schemata"

# Clean up legacy multi-worker directories so CI cache stays lean.
rm -rf "$APP_DIR/.build/mutate-workers"

echo "=== PicoSpot Mutation Testing (Mutant Schemata) ==="

python3 - "$APP_DIR" "$SCHEMATA_DIR" "${SWIFTPM_DISABLE_SANDBOX:-0}" "${MUTATE_SKIP_BASELINE:-0}" <<'EOF'
import concurrent.futures
import os
import subprocess
import sys
import time
from collections import defaultdict

app_dir = sys.argv[1]
schemata_dir = sys.argv[2]
disable_sandbox = sys.argv[3] == "1"
skip_baseline = sys.argv[4] == "1"
swift_flags = ["--disable-sandbox"] if disable_sandbox else []

# (id, name, rel_path, target, schemata_replacement, test_filter)
# Each schemata replacement uses `__isMutant(id)` so when PICOSPOT_MUTANT is unset
# the binary executes 100% original code, and when PICOSPOT_MUTANT=<id> is set
# only that single mutant branch is active.
MUTANTS = [
    (
        1,
        "Soloist: drop options_changed handler",
        "Sources/PicoSpot/Engine/SoloistProtocol.swift",
        'case "options_changed":',
        'case "options_changed" where !__isMutant(1):',
        "EngineBridgeLifecycleTests",
    ),
    (
        2,
        "Soloist: default missing playback_changed position to 0",
        "Sources/PicoSpot/Engine/SoloistProtocol.swift",
        'let posMs = uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"])',
        'let posMs: UInt32? = __isMutant(2) ? (uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"]) ?? 0) : (uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"]))',
        "EngineBridgeLifecycleTests",
    ),
    (
        3,
        "Soloist: invert auth_state logged_in flag",
        "Sources/PicoSpot/Engine/SoloistProtocol.swift",
        "loggedIn = flag",
        "loggedIn = __isMutant(3) ? !flag : flag",
        "EngineBridgeLifecycleTests",
    ),
    (
        4,
        "Soloist: break volume clamping upper bound",
        "Sources/PicoSpot/Engine/SoloistProtocol.swift",
        "let clamped = max(0, min(100, percent))",
        "let clamped = max(0, min(__isMutant(4) ? 90 : 100, percent))",
        "EngineBridgeLifecycleTests",
    ),
    (
        5,
        "EngineBridge: disable .device_id fallback",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "    private func readPersistedDeviceID() -> String? {",
        "    private func readPersistedDeviceID() -> String? {\n        if __isMutant(5) { return nil }",
        "EngineBridgeIntegrationTests/fullProcessAndWebSocketLifecycleIntegration",
    ),
    (
        6,
        "EngineBridge: disable stale soloist.pid cleanup",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "Self.terminateStaleSoloistIfNeeded(dataDir: configuration.dataDir)",
        "if !__isMutant(6) { Self.terminateStaleSoloistIfNeeded(dataDir: configuration.dataDir) }",
        "EngineBridgeIntegrationTests/staleSoloistProcessIsTerminatedBeforeLaunch",
    ),
    (
        7,
        "WebAPI: violate 2026 search limit=10 cap",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "limit", value: "10")',
        'URLQueryItem(name: "limit", value: __isMutant(7) ? "20" : "10")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        8,
        "WebAPI: violate 2026 artist albums limit=10 cap",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "include_groups", value: "album,single"),\n            // 2026 Web API rejects limits above 10 on artist albums with HTTP 400 "Invalid limit".\n            URLQueryItem(name: "limit", value: "10"),',
        'URLQueryItem(name: "include_groups", value: "album,single"),\n            URLQueryItem(name: "limit", value: __isMutant(8) ? "20" : "10"),',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        9,
        "WebAPI: revert library contains to deprecated /me/tracks/contains",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'baseURL.appendingPathComponent("v1/me/library/contains")',
        'baseURL.appendingPathComponent(__isMutant(9) ? "v1/me/tracks/contains" : "v1/me/library/contains")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        10,
        "WebAPI: revert library mutation to deprecated /me/tracks",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'baseURL.appendingPathComponent("v1/me/library")',
        'baseURL.appendingPathComponent(__isMutant(10) ? "v1/me/tracks" : "v1/me/library")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        11,
        "WebAPI: break 401 single-retry guard",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "case 401 where !didRefresh:",
        "case 401 where (__isMutant(11) ? didRefresh : !didRefresh):",
        "SpotifyWebAPIClientRetryTests",
    ),
    (
        12,
        "WebAPI: disable 429 fast-fail for long Retry-After",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "if rateLimitAttempts < 2, delay <= 5 {",
        "if rateLimitAttempts < 2, delay <= (__isMutant(12) ? 120 : 5) {",
        "SpotifyWebAPIClientRetryTests/rateLimited429WithLongRetryAfterFailsFast",
    ),
    (
        13,
        "WebAPI: drop playlist from search types",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'URLQueryItem(name: "type", value: "track,album,artist,playlist")',
        'URLQueryItem(name: "type", value: __isMutant(13) ? "track,album,artist" : "track,album,artist,playlist")',
        "SpotifyModelsTests|SpotifyWebAPIClientRetryTests",
    ),
    (
        14,
        "WebAPI: dump raw JSON instead of friendly error.message",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        "let detail = Self.friendlyErrorDetail(from: body)",
        "let detail = __isMutant(14) ? body : Self.friendlyErrorDetail(from: body)",
        "SpotifyWebAPIClientRetryTests",
    ),
    (
        15,
        "Models: drop 2026 playlist items.total decoding",
        "Sources/PicoSpot/API/SpotifyModels.swift",
        "if let items, items.total != nil {",
        "if !__isMutant(15), let items, items.total != nil {",
        "SpotifyModelsTests",
    ),
    (
        16,
        "OAuth: break token expiry leeway boundary (<= -> <)",
        "Sources/PicoSpot/Auth/OAuthPKCEClient.swift",
        "return expiresAt.timeIntervalSince(now) <= leeway",
        "return __isMutant(16) ? (expiresAt.timeIntervalSince(now) < leeway) : (expiresAt.timeIntervalSince(now) <= leeway)",
        "OAuthTokenExpiryTests",
    ),
    (
        17,
        "OAuth: break PKCE S256 base64url padding strip",
        "Sources/PicoSpot/Auth/OAuthPKCEClient.swift",
        '.replacingOccurrences(of: "=", with: "")',
        '.replacingOccurrences(of: "=", with: __isMutant(17) ? "=" : "")',
        "PKCETests",
    ),
    (
        18,
        "Popover: reset position to 0 when playback_changed omits position",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "        if let positionMs {\n            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)",
        "        if __isMutant(18) { currentPositionMs = positionMs ?? 0 }\n        if let positionMs {\n            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)",
        "PopoverBehaviorTests/playbackChangedWithNilPositionPreservesCurrentPosition",
    ),
    (
        19,
        "Popover: regress Spacebar play/pause when search is empty",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "if isEditingSearch && !searchField.stringValue.isEmpty {",
        "if __isMutant(19) ? isEditingSearch : (isEditingSearch && !searchField.stringValue.isEmpty) {",
        "PopoverBehaviorTests/spacebarPlaysWhenSearchIsEmptyEvenWithSearchFocusedAndTypesSpaceWhenQueryExists",
    ),
    (
        20,
        "Popover: drop library location preservation on popover close during search",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "resetBrowsingTasks(keepLocation: true)",
        "resetBrowsingTasks(keepLocation: __isMutant(20) ? !isSearching : true)",
        "PopoverBehaviorTests/closingPopoverDuringSearchPurgesSearchButKeepsLikedLibraryDestination",
    ),
    (
        21,
        "Popover: drop scroll-to-top reset when selecting first row",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "tableView.scrollRowToVisible(0)",
        "if !__isMutant(21) { tableView.scrollRowToVisible(0) }",
        "PopoverBehaviorTests/selectedFirstRowResetsScrollToTopAcrossListViewChanges",
    ),
    (
        22,
        "Popover: skip optimistic loading state on track activation",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "nowPlaying.setPlaybackState(.loading)",
        "if !__isMutant(22) { nowPlaying.setPlaybackState(.loading) }",
        "PopoverBehaviorTests/activatingTrackShowsImmediateLoadingState",
    ),
    (
        23,
        "Popover: leave optimistic loading state stuck after failed playback",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "let onFailure: () -> Void = { [weak self] in\n            self?.revertOptimisticPlaybackState()\n        }",
        "let onFailure: () -> Void = { [weak self] in\n            if !__isMutant(23) { self?.revertOptimisticPlaybackState() }\n        }",
        "PopoverBehaviorTests/failedTrackActivationRestoresPreviousPlaybackState",
    ),
    (
        24,
        "Popover: allow slow liked songs to overwrite opened playlist",
        "Sources/PicoSpot/UI/PopoverViewController+LibraryData.swift",
        "if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == destination {",
        "if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, (__isMutant(24) || self.playlistDetail == nil), self.libraryDestination == destination {",
        "PopoverBehaviorTests/slowLikedSongsDoesNotOverwritePlaylistOpenedFromSearch",
    ),
    (
        25,
        "Popover: show device transfer banner while popover is closed",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "guard !Task.isCancelled, let self, self.isPopoverVisible else { return }\n                self.showInfo(\"Connecting to \\(device.name)…\", autoDismissSeconds: 1.8)",
        "guard !Task.isCancelled, let self, (__isMutant(25) || self.isPopoverVisible) else { return }\n                self.showInfo(\"Connecting to \\(device.name)…\", autoDismissSeconds: 1.8)",
        "PopoverBehaviorTests/deviceTransferWhilePopoverClosedDoesNotShowBanner",
    ),
    (
        26,
        "Popover: skip liked-state rollback when non-current like fails",
        "Sources/PicoSpot/UI/PopoverViewController+Menus.swift",
        "controller?.revertLikedState(uri: track.uri, intendedSaved: true)",
        "if !__isMutant(26) { controller?.revertLikedState(uri: track.uri, intendedSaved: true) }",
        "PopoverBehaviorTests/failedLikeActionOnNonCurrentTrackRollsBackOptimisticState",
    ),
    (
        27,
        "Popover: skip progress catch-up when reopening popover",
        "Sources/PicoSpot/UI/PopoverViewController.swift",
        "        installKeyMonitor()\n        advanceProgressToNow()",
        "        installKeyMonitor()\n        if !__isMutant(27) { advanceProgressToNow() }",
        "PopoverBehaviorTests/hiddenProgressCatchesUpAndClampsToDuration",
    ),
    (
        28,
        "ArtworkCache: evict protected Now Playing artwork in LRU",
        "Sources/PicoSpot/UI/ArtworkCache.swift",
        "guard let evictIndex = recency.firstIndex(where: { $0 != protectedKey }) else {",
        "guard let evictIndex = (__isMutant(28) ? (recency.isEmpty ? nil : 0) : recency.firstIndex(where: { $0 != protectedKey })) else {",
        "ArtworkCacheTests",
    ),
    (
        29,
        "Soloist: default missing position_sync position_ms to 0",
        "Sources/PicoSpot/Engine/SoloistProtocol.swift",
        'guard let posMs = uint32Value(posDict["position_ms"]) ?? uint32Value(json["position_ms"]) else {\n                return []\n            }',
        'guard let posMs: UInt32 = __isMutant(29) ? (uint32Value(posDict["position_ms"]) ?? uint32Value(json["position_ms"]) ?? 0) : (uint32Value(posDict["position_ms"]) ?? uint32Value(json["position_ms"])) else {\n                return []\n            }',
        "EngineBridgeLifecycleTests",
    ),
    (
        30,
        "KeychainStore: create credentials temp file with 0644 instead of 0600",
        "Sources/PicoSpot/Auth/KeychainStore.swift",
        "let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)",
        "let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL, __isMutant(30) ? 0o644 : 0o600)",
        "AuthAndAPIIntegrationTests",
    ),
    (
        31,
        "TrackRowView: bypass synchronous cached thumbnail fast-path",
        "Sources/PicoSpot/UI/TrackRowView.swift",
        "if let artworkURL, let cached = cache.cachedImage(for: artworkURL, maxPixelSize: 80) {",
        "if !__isMutant(31), let artworkURL, let cached = cache.cachedImage(for: artworkURL, maxPixelSize: 80) {",
        "PopoverBehaviorTests/trackRowUsesCachedThumbnailImmediatelyWithoutRefetching",
    ),
    (
        32,
        "WebAPI: break liked albums endpoint path",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'baseURL.appendingPathComponent("v1/me/albums")',
        'baseURL.appendingPathComponent(__isMutant(32) ? "v1/me/tracks" : "v1/me/albums")',
        "SpotifyModelsTests|PopoverBehaviorTests/likedAlbumsPaginationCountsNullEntriesUsingRawItemCount",
    ),
    (
        33,
        "WebAPI: break album library URI prefix",
        "Sources/PicoSpot/API/SpotifyWebAPIClient.swift",
        'albumID.hasPrefix("spotify:") ? albumID : "spotify:album:\\(albumID)"',
        'albumID.hasPrefix("spotify:") ? albumID : (__isMutant(33) ? "spotify:track:\\(albumID)" : "spotify:album:\\(albumID)")',
        "SpotifyModelsTests",
    ),
    (
        34,
        "PlaybackStarter: disable device activation retry on HTTP 404",
        "Sources/PicoSpot/Playback/PlaybackStarter.swift",
        "return status == 404 || status == 502 || status == 503 || status == 504",
        "return (!__isMutant(34) && status == 404) || status == 502 || status == 503 || status == 504",
        "AppShellTests/playbackStarterActivatesDeviceAndRetriesLikedSongsCollectionOn404",
    ),
    (
        35,
        "EngineBridge: disable .device_id reload on auth_state logged_in",
        "Sources/PicoSpot/Engine/EngineBridge.swift",
        "if loggedIn, (deviceID == nil || deviceID?.isEmpty == true),",
        "if !__isMutant(35), loggedIn, (deviceID == nil || deviceID?.isEmpty == true),",
        "EngineBridgeIntegrationTests/deviceIDWrittenAfterAuthIsDiscoveredAndActivateSendsOnlyActivateCommand",
    ),
]

# Mutants whose failure mode is a long sleep/backoff that is expected to hit
# the per-mutant timeout instead of exiting non-zero (mutant #12 triggers a
# Retry-After sleep far longer than the timeout). Only these may count a
# timeout as KILLED; any other timeout is reported separately as TIMEOUT and
# fails the run.
EXPECT_TIMEOUT_MUTANT_IDS = {12}

RUNTIME_SWIFT = """import Foundation

private let __activeMutantID: Int = Int(ProcessInfo.processInfo.environment["PICOSPOT_MUTANT"] ?? "") ?? 0

@inline(__always)
func __isMutant(_ id: Int) -> Bool {
    __activeMutantID == id
}
"""


def write_if_changed(path: str, content: bytes) -> None:
    if os.path.exists(path):
        try:
            if open(path, "rb").read() == content:
                return
        except OSError:
            pass
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(content)


t_start = time.monotonic()

# 1. Build transformed file map for mutated files in memory first (fail fast on missing target).
mutants_by_file = defaultdict(list)
for m in MUTANTS:
    mutants_by_file[m[2]].append(m)

transformed_files = {}
for rel_path, file_mutants in mutants_by_file.items():
    content = open(os.path.join(app_dir, rel_path), "r", encoding="utf-8").read()
    for mid, name, _, target, replacement, _ in file_mutants:
        if target not in content:
            print(f"[{mid:02d}/{len(MUTANTS)}] [ERROR] Target not found in {rel_path}: {name}")
            sys.exit(2)
        content = content.replace(target, replacement, 1)
    transformed_files[rel_path] = content.encode("utf-8")

# 2. Sync Package.swift, Sources/, Tests/ into schemata_dir (preserving mtimes of unchanged files).
os.makedirs(schemata_dir, exist_ok=True)
write_if_changed(
    os.path.join(schemata_dir, "Package.swift"),
    open(os.path.join(app_dir, "Package.swift"), "rb").read(),
)

runtime_rel = os.path.join("Sources", "PicoSpot", "__MutantRuntime.swift")
expected_files = {"Package.swift", runtime_rel}
write_if_changed(os.path.join(schemata_dir, runtime_rel), RUNTIME_SWIFT.encode("utf-8"))

for subdir in ("Sources", "Tests"):
    src_sub = os.path.join(app_dir, subdir)
    for dirpath, _, filenames in os.walk(src_sub):
        for fn in filenames:
            if fn == ".DS_Store":
                continue
            src_full = os.path.join(dirpath, fn)
            rel = os.path.relpath(src_full, app_dir)
            expected_files.add(rel)
            data = transformed_files.get(rel)
            if data is None:
                data = open(src_full, "rb").read()
            write_if_changed(os.path.join(schemata_dir, rel), data)

for subdir in ("Sources", "Tests"):
    dst_sub = os.path.join(schemata_dir, subdir)
    if not os.path.isdir(dst_sub):
        continue
    for dirpath, _, filenames in os.walk(dst_sub):
        for fn in filenames:
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, schemata_dir)
            if rel not in expected_files:
                os.remove(full)

# 3. Single compile of the schemata test bundle.
t_build0 = time.monotonic()
print(f"Building schemata test bundle in {schemata_dir}...")
build_res = subprocess.run(
    ["swift", "build", "--build-tests", *swift_flags],
    cwd=schemata_dir,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.PIPE,
    text=True,
)
if build_res.returncode != 0:
    print(f"[ERROR] Schemata build failed:\n{build_res.stderr}", file=sys.stderr)
    sys.exit(1)
t_build = time.monotonic() - t_build0

# 4. Locate swiftpm-testing-helper + compiled test binary to bypass SwiftPM
#    manifest evaluation and .build/.lock serialization (automatic fallback to
#    `swift test --skip-build` if unavailable).
def find_direct_runner():
    try:
        swift_bin = subprocess.check_output(["xcrun", "-f", "swift"], text=True).strip()
        helper = os.path.normpath(
            os.path.join(os.path.dirname(swift_bin), "..", "libexec", "swift", "pm", "swiftpm-testing-helper")
        )
        if not os.access(helper, os.X_OK):
            return None
        build_root = os.path.join(schemata_dir, ".build")
        bin_path = None
        for dirpath, dirnames, _ in os.walk(build_root):
            if "PicoSpotPackageTests.xctest" in dirnames:
                candidate = os.path.join(
                    dirpath, "PicoSpotPackageTests.xctest", "Contents", "MacOS", "PicoSpotPackageTests"
                )
                if os.path.isfile(candidate):
                    bin_path = candidate
                    break
        if bin_path is None:
            return None

        extra_env = {}
        try:
            dev_dir = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
            fw_dirs = [
                os.path.join(dev_dir, "Platforms", "MacOSX.platform", "Developer", "Library", "Frameworks"),
                os.path.join(dev_dir, "Library", "Frameworks"),
            ]
            fw_dirs = [d for d in fw_dirs if os.path.isdir(d)]
            if fw_dirs:
                existing = os.environ.get("DYLD_FRAMEWORK_PATH", "")
                extra_env["DYLD_FRAMEWORK_PATH"] = ":".join(fw_dirs + ([existing] if existing else []))
            lib_dirs = [
                os.path.join(dev_dir, "Platforms", "MacOSX.platform", "Developer", "usr", "lib"),
                os.path.join(dev_dir, "usr", "lib"),
            ]
            lib_dirs = [d for d in lib_dirs if os.path.isdir(d)]
            if lib_dirs:
                existing = os.environ.get("DYLD_LIBRARY_PATH", "")
                extra_env["DYLD_LIBRARY_PATH"] = ":".join(lib_dirs + ([existing] if existing else []))
        except Exception:
            pass

        # Smoke-test that dlopen(@rpath/Testing.framework) succeeds before enabling.
        probe_env = os.environ.copy()
        probe_env.update(extra_env)
        probe_env.pop("PICOSPOT_MUTANT", None)
        probe = subprocess.run(
            [helper, "--test-bundle-path", bin_path, "--testing-library", "swift-testing", "--list-tests"],
            cwd=schemata_dir,
            env=probe_env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if probe.returncode != 0:
            return None
        return (helper, bin_path, extra_env)
    except Exception:
        return None


direct_runner = find_direct_runner()


def make_test_cmd(test_filter=None):
    if direct_runner is not None:
        helper, bin_path, _extra_env = direct_runner
        cmd = [helper, "--test-bundle-path", bin_path, "--testing-library", "swift-testing", "--quiet"]
        if test_filter:
            cmd.extend(["--filter", test_filter])
        return cmd
    cmd = ["swift", "test", "--skip-build", *swift_flags, "--quiet"]
    if test_filter:
        cmd.extend(["--filter", test_filter])
    return cmd


# 5. Verify baseline passes with PICOSPOT_MUTANT unset on the schemata binary.
base_env = os.environ.copy()
base_env.pop("PICOSPOT_MUTANT", None)
if direct_runner is not None:
    base_env.update(direct_runner[2])
if not skip_baseline:
    t_base0 = time.monotonic()
    base_res = subprocess.run(
        make_test_cmd(),
        cwd=schemata_dir,
        env=base_env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if base_res.returncode != 0:
        out = (base_res.stdout or "") + (base_res.stderr or "")
        print(f"[ERROR] Schemata baseline failed (PICOSPOT_MUTANT unset):\n{out}", file=sys.stderr)
        sys.exit(1)
    t_base = time.monotonic() - t_base0
    summary = next(
        (line.strip() for line in (base_res.stderr + "\n" + base_res.stdout).splitlines() if "Test run with" in line),
        None,
    )
    if summary:
        print(f"Baseline: {summary}")
    else:
        print(f"Baseline passed in {t_base:.1f}s")
else:
    t_base = 0.0

# 6. Execute all mutants in parallel with --skip-build / direct test runner.
cpu_count = os.cpu_count() or 2
num_workers = int(os.environ.get("MUTATE_WORKERS", str(max(1, min(cpu_count, 8)))))


def run_mutant(mutant):
    mid, name, _rel, _target, _repl, test_filter = mutant
    env = base_env.copy()
    env["PICOSPOT_MUTANT"] = str(mid)
    expects_timeout = mid in EXPECT_TIMEOUT_MUTANT_IDS or "Retry-After" in name
    timeout_s = 1.5 if ("Retry-After" in name or expects_timeout) else 15
    try:
        res = subprocess.run(
            make_test_cmd(test_filter),
            cwd=schemata_dir,
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout_s,
        )
        if res.returncode != 0:
            return (mid, name, "KILLED", False)
        # Safety net: verify against full unfiltered suite before declaring SURVIVED.
        res_full = subprocess.run(
            make_test_cmd(),
            cwd=schemata_dir,
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=25,
        )
        if res_full.returncode != 0:
            return (mid, name, "KILLED", False)
        return (mid, name, "SURVIVED", False)
    except subprocess.TimeoutExpired:
        if expects_timeout:
            return (mid, name, "KILLED", True)
        return (mid, name, "TIMEOUT", False)


# Schedule heavier integration/timeout mutants first to minimize parallel tail latency.
scheduled_mutants = sorted(
    MUTANTS,
    key=lambda m: (
        0 if (m[0] in EXPECT_TIMEOUT_MUTANT_IDS or "IntegrationTests" in m[5]) else 1,
        m[0],
    ),
)

t_run0 = time.monotonic()
with concurrent.futures.ThreadPoolExecutor(max_workers=num_workers) as pool:
    results = list(pool.map(run_mutant, scheduled_mutants))
t_run = time.monotonic() - t_run0

results.sort(key=lambda r: r[0])
killed = 0
survived = []
timed_out = []
for mid, name, status, expected_timeout in results:
    if status == "KILLED":
        killed += 1
        suffix = " (expected timeout)" if expected_timeout else ""
        print(f"[{mid:02d}/{len(MUTANTS)}] KILLED   - {name}{suffix}")
    elif status == "TIMEOUT":
        timed_out.append(name)
        print(f"[{mid:02d}/{len(MUTANTS)}] TIMEOUT  - {name} (unexpected timeout; not counted as killed)")
    else:
        survived.append(name)
        print(f"[{mid:02d}/{len(MUTANTS)}] SURVIVED - {name}")

total_elapsed = time.monotonic() - t_start
score = (killed / len(MUTANTS)) * 100.0
print(
    f"\nMutation Score: {killed}/{len(MUTANTS)} ({score:.1f}%) "
    f"in {total_elapsed:.1f}s (build {t_build:.1f}s, baseline {t_base:.1f}s, mutants {t_run:.1f}s, {num_workers} workers)"
)
if survived:
    print("Surviving mutants:")
    for s in survived:
        print(f"  - {s}")
if timed_out:
    print("Unexpected timeouts (not counted as killed):")
    for t in timed_out:
        print(f"  - {t}")
if survived or timed_out:
    sys.exit(1)
EOF
