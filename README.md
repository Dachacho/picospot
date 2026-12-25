# PicoSpot

**The lightest standalone native macOS Spotify client.**

No Electron. No WebView. No SwiftUI. No official Spotify desktop app running in the background.
Pure **AppKit (Swift)** frontend + embedded **Rust `librespot`** audio & Spotify Connect engine linked via a single C FFI static library.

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

- **Spotify Premium** account (required by `librespot` and Spotify's 2026 Personal Tier API).
- **BYO Spotify Developer Client ID** from [developer.spotify.com](https://developer.spotify.com/dashboard) with Redirect URI `http://127.0.0.1:8888/callback` (entered once in PicoSpot's setup view; stored in macOS Keychain).
- **Xcode Command Line Tools / Swift 6+** (`/usr/bin/swift`).
- **Rust toolchain (`rustup`)**:
  ```bash
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
  ```

## Architecture

- **`core/`** — Embedded Rust `librespot` audio & Spotify Connect static library (`libpicospot_core.a`) exposing a C ABI in `core/include/picospot_core.h`.
- **`app/`** — Pure AppKit Swift 6 macOS menu bar app (`LSUIElement`, Carbon global hotkey, `MPRemoteCommandCenter`, Keychain, `URLSession` Web API).
- **`scripts/`** — Release `.app` packager (`build.sh`) and RAM/CPU/footprint benchmark script (`bench.sh`).

## Build & Benchmark

```bash
# Build release .app bundle into ./dist/PicoSpot.app
./scripts/build.sh release

# Measure physical footprint, RSS, CPU, and bundle size
./scripts/bench.sh
```
