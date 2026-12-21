# AudioAnchor ⚓️

A lightweight macOS menu bar app that keeps your preferred audio input and output devices active.

Rank your devices by priority once. Whenever devices connect, disconnect, or macOS tries to hijack your defaults (like switching to an AirPods mic), AudioAnchor automatically restores your highest-priority connected device.

## Features

- 🎚️ **Priority-based switching** — Set your preferred device order; the top connected device always wins.
- 🎧 **Independent controls** — Separate priority lists and auto-switch toggles for inputs and outputs.
- 🧠 **Device memory** — Remembers devices while disconnected so you can pre-rank your setups, with automatic 30-day pruning plus show/hide and bulk cleanup for offline entries.
- 📡 **AirPlay-friendly** — Yields when you explicitly switch to an AirPlay speaker in macOS instead of fighting it, and never remembers dead AirPlay sessions.
- ⚡️ **Quick switch** — Click any device in the list to immediately set it as default.
- 🚀 **Launch at login** — Native `SMAppService` integration.
- 🪶 **Lightweight** — Built with native Swift/SwiftUI; lives quietly in the menu bar. macOS 13+.

## Installation

### Homebrew

```sh
brew tap danielmeint/tap
brew trust danielmeint/tap
brew install --cask audioanchor
```

### Manual

Download the latest release from the [Releases](https://github.com/danielmeint/audioanchor/releases) page and move `AudioAnchor.app` to your `/Applications` folder.

### Build from source

Requires macOS 13+ and Xcode 15+ (Swift 5.9+).

```sh
git clone https://github.com/danielmeint/audioanchor.git
cd audioanchor
./build.sh --run
```

## How It Works

AudioAnchor interfaces directly with the CoreAudio HAL (`CoreAudioService.swift`) to listen for hardware changes and default device updates in real time.

Devices are tracked by their CoreAudio UID rather than their transient device ID, so your priority order survives reboots and reconnects. When a change occurs, `AudioManager.swift` reasserts the highest-priority connected device as the system default.

```
Sources/AudioAnchor/
├── AudioAnchorApp.swift    # App entry point & MenuBarExtra scene
├── AudioDevice.swift       # Models & CoreAudio scope/direction mapping
├── AudioServicing.swift    # Protocol boundary over CoreAudio (swappable in tests)
├── CoreAudioService.swift  # CoreAudio HAL wrapper
├── AudioManager.swift      # State management, persistence & priority logic
├── LoginItem.swift         # Launch-at-login integration
└── Views.swift             # SwiftUI menu bar interface
```

Run the test suite with `swift test`.

## Releasing

Builds are Developer ID–signed, notarized, and stapled by [`.github/workflows/release.yml`](.github/workflows/release.yml) when a `v*` tag is pushed, then published to the Homebrew tap. See [RELEASING.md](RELEASING.md) for the signing setup and how to cut a release.

## License

[MIT](LICENSE) — inspired by [tobi/AudioPriorityBar](https://github.com/tobi/AudioPriorityBar) and [deweller/switchaudio-osx](https://github.com/deweller/switchaudio-osx).
