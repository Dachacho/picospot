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

## Commands
```bash
(cd app && swift test)          # Unit + integration tests (real process/WS & 0600 store)
./scripts/mutate.sh             # Mutation tests (isolated temp copy, target 100%)
./scripts/e2e.sh                # Live E2E against real Spotify account & running Soloist
./scripts/build.sh release      # Build & sign dist/PicoSpot.app
./scripts/bench.sh              # Measure physical footprint, RSS, CPU, and bundle size
```

## Performance Budgets (`SPEC.md §6`)
- Release `.app` bundle: **≤ 18 MB**
- Idle RAM (popover closed): **≤ 35 MB** `phys_footprint` (**≤ 45 MB** streaming)
- Idle CPU (popover closed): **≤ 0.1%**
