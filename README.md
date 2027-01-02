# PicoSpot

**A 1.6 MB standalone native macOS menu bar Spotify client.**

No Electron. No WebView. No SwiftUI. No third-party packages. No official Spotify desktop app running in the background.  
Pure **AppKit (Swift 6)** frontend + headless **Spotify Soloist** audio engine driven over a local loopback WebSocket (`127.0.0.1`).

```bash
brew install --cask --no-quarantine dachacho/tap/picospot
```

> macOS 15+ (Apple Silicon) · Spotify Premium · Also available as a direct download on [GitHub Releases](https://github.com/Dachacho/picospot/releases) · See [Install & Setup](#install-v002-alpha) below for the one-time Soloist + Client ID setup.

![PicoSpot](design/PicoSpot.png)

## Why PicoSpot?

| Metric | Official Spotify Desktop | PicoSpot (`v0.0.2`, measured) |
| :--- | :--- | :--- |
| **Release `.app` Size** | ~300+ MB | **1.6 MB** (1.5 MB binary) |
| **UI Process Idle RAM** | — | **~44 MB** `phys_footprint` (40 MB RSS) |
| **UI Process Idle CPU** | — | **0.0%** (zero background polling) |
| **Soloist Audio Engine RAM** | — | **~67 MB** `phys_footprint` |
| **Combined Footprint (UI + Soloist)** | 500 MB – 1.5 GB+ | **~111 MB** `phys_footprint` (~0.9% CPU) |
| **Accessibility Permission** | — | **None** (Carbon `RegisterEventHotKey`) |

> Measured on macOS 15 (Apple Silicon) via `./scripts/bench.sh` with the popover closed after ~20h uptime. Run `./scripts/bench.sh` on your machine to check your own combined PicoSpot + Soloist footprint.

## Features

- **Menu bar native (`LSUIElement`):** Zero Dock clutter, translucent macOS popover (`340 × 480 pt`), optional menu bar track title, adaptive album-cover accent tinting.
- **Instant keyboard control:** Global `⌘⇧Space` toggle with immediate search focus, category filter pills (`All`, `Songs`, `Artists`, `Albums`, `Playlists`), Top Result card, recent searches, and quick hover actions.
- **Full library navigation:** Home (`Jump Back In` & `Recently Played`), Playlists, Liked Songs, Liked Albums, Up Next queue, Recently Played, plus artist/album/playlist drill-down.
- **Standalone audio + Spotify Connect:** Plays directly on your Mac via headless Spotify Soloist, acts as a Spotify Connect target, and switches output devices from the player footer.
- **Native macOS media integration:** Hardware media keys (`F7`/`F8`/`F9`), AirPods controls, Control Center / Lock Screen Now Playing metadata, artwork, and scrubbing.
- **Strict memory hygiene:** Album artwork downsampled via `ImageIO` (`128 px` Now Playing, `80 px` list rows, 16-entry LRU); search state and non-active thumbnails purged on popover close.

## Requirements (Alpha `0.0.2`)

- **macOS 15+ (Apple Silicon)**
- **Spotify Premium** account (required by Spotify Soloist and Spotify's Personal Tier Web API)
- **Official Spotify Soloist binary** (not bundled — Spotify does not permit redistributing Soloist binaries; PicoSpot installs it for you via an in-app file picker)
- **Your own Spotify Developer Client ID + Soloist API Key** (free at [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard))

## Install (`v0.0.2` Alpha)

### 1. Install PicoSpot

**Option A — Homebrew (recommended):**
```bash
brew install --cask --no-quarantine dachacho/tap/picospot
open /Applications/PicoSpot.app
```

**Option B — Manual download:**  
Download `PicoSpot-v0.0.2-macos-arm64.zip` from [GitHub Releases](https://github.com/Dachacho/picospot/releases), unzip it, and drag `PicoSpot.app` to `/Applications`.

Because alpha releases are **ad-hoc signed** (not notarized with a paid Apple Developer account), clear macOS Gatekeeper quarantine once before first launch if you installed manually:

```bash
xattr -cr /Applications/PicoSpot.app
open /Applications/PicoSpot.app
```

### 2. Install Spotify Soloist (No Terminal Needed)
1. Download the official macOS Apple Silicon build from [Spotify Soloist Downloads](https://developer.spotify.com/documentation/soloist/downloads) (or click **Get Soloist ↗** right inside PicoSpot's setup screen).
2. Click **Install Binary…** in PicoSpot's setup screen (or right-click the menu bar icon → **Install / Update Soloist…**) and select the downloaded `soloist` binary or `.tar.gz`/`.zip` archive. PicoSpot automatically unpacks it, strips quarantine, sets executable permissions, and installs it to `~/Library/Application Support/PicoSpot/bin/soloist`.

> **Note:** Spotify Soloist builds have a rolling 90-day expiry window — when Spotify publishes a newer build, use **Install / Update Soloist…** from the menu bar to swap it in one click.

### 3. Connect Spotify & Pair Audio (~2 minutes)
1. Open the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) and create an app with Redirect URI:
   ```text
   http://127.0.0.1:8898/login
   ```
2. Generate a **Spotify Soloist API Key** in the Dashboard.
3. Paste both your **Client ID** and **Soloist API Key** into PicoSpot's setup screen and click **Sign in with Spotify** (uses OAuth 2.0 PKCE — no Client Secret needed; credentials stay locally in `0600` `~/Library/Application Support/PicoSpot/credentials.json`).
4. **One-time Connect pairing:** Open Spotify on your phone on the same Wi-Fi and select **PicoSpot** in the Spotify Connect device picker once. After pairing, PicoSpot plays directly on your Mac.

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘⇧Space` | Toggle popover from anywhere & focus search |
| `⌘1` – `⌘6` | Switch view: Home, Playlists, Liked Songs, Liked Albums, Up Next, Recently Played |
| `⌘F` | Focus search bar |
| `⌥←` / `⌥→` | Cycle search filter pills (`All`, `Songs`, `Artists`, `Albums`, `Playlists`) |
| `↑` / `↓` / `Return` | Navigate and play / open selected row |
| `Space` | Play / Pause (when search is empty) |
| `⌘.` / `⌘[` / `⌘]` | Play/Pause, Previous track, Next track |
| `⌘L` | Like / Unlike current track |
| `⌘K` | Toggle Actions panel (Volume `←`/`→`, Shuffle, Repeat, Device switcher) |
| `←` / `Esc` | Back from detail view / progressive dismiss (Actions → Search → Detail → Close) |

Right-click (or Control-click) the menu bar icon for playback controls, menu bar track title toggle, Launch at Login, engine status, reconnect, **Copy Diagnostics**, and sign-out.

## Architecture

- **`app/Sources/PicoSpot/`** — Pure AppKit Swift 6 menu bar app (`AppDelegate`, `StatusBarController`, Carbon `GlobalHotkeyManager`, `MediaKeyController`, `OAuthPKCEClient`, `KeychainStore`, `SpotifyWebAPIClient`, `EngineBridge`, `ArtworkCache`, and AppKit views).
- **`EngineBridge`** — Spawns headless `soloist` on loopback `127.0.0.1:0`, passes the Soloist API key over `stdin` (never argv), verifies/cleans stale PIDs, and syncs playback state via WebSocket push events.
- **`scripts/`** — Verification gate (`check.sh`), mutant schemata runner (`mutate.sh`), `.app` packager (`build.sh`), live E2E (`e2e.sh`), and footprint/CPU benchmarker (`bench.sh`).

## Build from Source, Test & Benchmark

Requires Xcode Command Line Tools / Swift 6+ on macOS 15+.

```bash
# Default finish gate: 1 build + full test suite + 100% mutation score
./scripts/check.sh

# Above + release .app build & <= 18 MB bundle check
./scripts/check.sh --release

# Build & ad-hoc sign dist/PicoSpot.app
./scripts/build.sh release

# Live E2E check against your real Spotify Premium account & Soloist
./scripts/e2e.sh

# Measure physical footprint, RSS, 60s idle CPU, and bundle size
./scripts/bench.sh
```

## License

[MIT](LICENSE)
