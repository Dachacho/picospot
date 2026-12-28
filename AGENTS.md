# AGENTS.md — PicoSpot

Pure **AppKit (Swift 6)** macOS menu bar Spotify client + headless **Spotify Soloist** audio engine over loopback WebSocket (`ws://127.0.0.1:0`).

## Non-Negotiable Rules
- **Pure AppKit + Apple frameworks only:** No SwiftUI, no WebView, no Electron, no third-party SwiftPM packages.
- **No background polling:** State arrives via Soloist WS push events; progress timer runs only when popover is visible AND playing.
- **Memory hygiene:** Downsample artwork via `CGImageSourceCreateThumbnailAtIndex` (`128px` Now Playing, `80px` rows, max 16 LRU entries); purge non-active artwork and search results on popover close.
- **Zero Accessibility prompts:** Global hotkey uses Carbon `RegisterEventHotKey`.
- **Secrets:** Never hardcode Client IDs, tokens, or API keys. Credentials live in `0600` `~/Library/Application Support/PicoSpot/credentials.json`. Pass Soloist API key via stdin to `setup-api-key`, never argv.

## 2026 Spotify Web API & Soloist Gotchas
- **Search cap:** Always request `limit=10` on `/v1/search`.
- **Like / Unlike / Contains:** Use `/v1/me/library/contains?uris=spotify:track:<id>` and `PUT`/`DELETE /v1/me/library?uris=spotify:track:<id>` (`/v1/me/tracks` mutations & contains return `403`).
- **Playlists:** Decode `items.total` (fallback `tracks.total`) on playlist objects; fetch tracks from `/v1/playlists/{id}/items` first (fallback `/tracks` on `404`).
- **Soloist WS:** Handle `options_changed` for shuffle/repeat sync; `playback_changed` omits `position` (preserve current position — never reset to `0`).
- **Process lifecycle:** Fall back to `<dataDir>/.device_id` if `device_id=` wasn't parsed from logs; clean up stale `soloist.pid` (verified via `proc_pidpath`) before starting; handle `SIGTERM` via `NSApp.terminate(nil)`.

## Testing Strategy (Right Layer Per Change)
Every bug fix or feature must ship with an automated regression test at the cheapest layer that catches it:
- **Unit tests (`app/Tests/`):** Pure logic, parsers, URL builders, model decoding, `ArtworkCache` LRU/purge, and `PopoverViewController` UI state (status labels, keyboard nav, nil-position handling).
- **Integration tests (`app/Tests/*IntegrationTests.swift`):** Real OS/process/network/disk boundaries (`EngineBridge` + fake `soloist` WS process + stale `soloist.pid` cleanup + `.device_id` fallback, `AuthManager` + `0600` `KeychainStore` + `SpotifyWebAPIClient`).
- **Mutation tests (`./scripts/mutate.sh`):** Guard high-risk invariants (2026 API compliance, auth/retry guards, WS protocol, orphan cleanup, nil-position preservation). Keep mutation score at **100%**.
- **Live E2E (`./scripts/e2e.sh`):** Opt-in contract verification against a real Spotify Premium account & running `soloist` (do not put pure UI edge cases here).

## Commands
```bash
./scripts/check.sh              # Default finish gate: 1 build + full test suite + 100% mutation score
./scripts/check.sh --release    # Above + release .app build & <= 18 MB bundle check (for PRs/merges)
(cd app && swift test --filter <Name>) # Fast targeted test run while iterating
./scripts/e2e.sh                # Live E2E against real Spotify account & running Soloist
./scripts/build.sh release      # Build & sign dist/PicoSpot.app
./scripts/bench.sh              # Measure physical footprint, RSS, CPU (60s sample), and bundle size
```
Prefer `./scripts/check.sh` over running `swift test` and `./scripts/mutate.sh` separately — `mutate.sh` already runs the full unfiltered test suite as its unmutated baseline, so running both compiles and executes the suite twice.

## Performance Budgets (`SPEC.md §6`)
- Release `.app` bundle: **≤ 18 MB**
- Idle RAM (popover closed): **≤ 35 MB** `phys_footprint` (**≤ 45 MB** streaming)
- Idle CPU (popover closed): **≤ 0.1%**
