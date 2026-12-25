# PicoSpot

**The lightest standalone native macOS Spotify client.**

No Electron. No WebView. No SwiftUI. No official Spotify desktop app running in the background.
Pure **AppKit (Swift)** frontend + headless **Spotify Soloist** audio engine driven over a local loopback WebSocket.

## Target Performance Budget

| Metric | Official Spotify / Browser | PicoSpot Target |
| :--- | :--- | :--- |
| **Idle RAM (popover closed)** | 500 MB – 1.5 GB | **20 – 35 MB** |
| **Active Streaming RAM** | 600 MB – 1.5 GB+ | **30 – 45 MB** |
| **Idle CPU** | 1 – 5% | **~0.0%** |
| **Streaming CPU** | 3 – 10% | **< 1.0%** |
| **Cold Start to Menu Bar** | 2 – 5 s | **< 100 ms** |
| **Release `.app` Size** | ~300+ MB | **10 – 18 MB** |

## Prerequisites (macOS Apple Silicon / macOS 15+)

- **Spotify Premium** account (required by Spotify Soloist and Spotify's 2026 Personal Tier API).
- **BYO Spotify Developer Client ID** from [developer.spotify.com](https://developer.spotify.com/dashboard) with Redirect URI `http://127.0.0.1:8898/login` (entered once in PicoSpot's setup view; stored in `~/Library/Application Support/PicoSpot/credentials.json`).
- **Spotify Soloist API Key** generated from the Spotify Developer Dashboard (entered once in setup; stored alongside the credentials).
- **Spotify Soloist binary** available at any of:
  - `~/Library/Application Support/PicoSpot/bin/soloist`
  - `Contents/Resources/soloist` inside the app bundle
  - `/opt/homebrew/bin/soloist`, `/usr/local/bin/soloist`, or `~/.local/bin/soloist`
- **Xcode Command Line Tools / Swift 6+** (`/usr/bin/swift`).

## Architecture

- **`app/`** — Pure AppKit Swift 6 macOS menu bar app (`LSUIElement`, Carbon global hotkey, `MPRemoteCommandCenter`, credential store, `URLSession` Web API).
  - `EngineBridge` launches the local headless `soloist` process with `-w 127.0.0.1:0`, waits for its `ws.port` file, and drives playback over Soloist's local WebSocket JSON protocol.
- **`scripts/`** — Release `.app` packager (`build.sh`) and RAM/CPU/footprint benchmark script (`bench.sh`).

## Build, Test & Benchmark

```bash
# Run unit + integration tests (real process/WS & credential store)
(cd app && swift test)

# Run mutation tests against core protocol, API, and auth logic
./scripts/mutate.sh

# Run live E2E verification against your real Spotify account & Soloist
./scripts/e2e.sh

# Build release .app bundle into ./dist/PicoSpot.app
./scripts/build.sh release

# Measure physical footprint, RSS, CPU, and bundle size
./scripts/bench.sh
```
