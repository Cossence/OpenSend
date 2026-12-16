<img src="docs/icon.png" alt="OpenSend icon" width="128">

# OpenSend

A free, open-source, native macOS file manager for Android phones over USB.
It looks and behaves like Finder, and works on Apple silicon and Intel Macs.

[![CI](https://github.com/Cossence/OpenSend/actions/workflows/ci.yml/badge.svg)](https://github.com/Cossence/OpenSend/actions/workflows/ci.yml)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)

## Features

- Icon, list and column views, Quick Look, drag and drop, ⌘C / ⌘V with Finder
- Side-by-side Mac and phone panes
- Copies with pause, resume after disconnect, and files over 4 GB
- Photo backup that copies only what's new
- Storage analyser with a clean-up that asks before deleting
- Optional faster copies over USB debugging (adb)

## Install

Requires macOS 14 Sonoma or later.

With [Homebrew](https://brew.sh):

```bash
brew trust cossence/tap
brew install --cask cossence/tap/opensend
```

Or by hand:

1. Download `OpenSend-<version>.dmg` from
   [Releases](https://github.com/Cossence/OpenSend/releases). One download covers
   both Apple silicon and Intel.
2. Open it and drag **OpenSend** to **Applications**.
3. Builds that are not notarized by Apple are blocked on first launch. Open
   **System Settings ▸ Privacy & Security** and choose **Open Anyway**.

You can check a download against the published `.sha256` file:

```bash
shasum -a 256 -c OpenSend-*.dmg.sha256
```

## Connect your phone

Plug it in, unlock it, and choose **File transfer** in the phone's USB notification.
If another app (Image Capture, Photos) has claimed the phone, OpenSend says which to quit.

## Build from source

Needs Xcode 26 or later, plus Go and pkg-config (`brew install go pkg-config`).

```bash
scripts/build-engine.sh   # MTP engine, universal
swift test                # tests
scripts/build-app.sh      # build/OpenSend.app
scripts/make-dmg.sh       # build/OpenSend-<version>.dmg
```

Without the engine, debug builds (`swift run`) still work with a demo phone.

## Privacy

OpenSend has no accounts or analytics. Its only network requests check GitHub for
updates and download them ([Sparkle](https://sparkle-project.org)); you can turn
this off in Settings. File listings
from the last storage analysis are kept on your Mac in
`~/Library/Application Support/OpenSend/`.

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Tested phones](docs/TESTED_DEVICES.md)
- [Releasing](docs/RELEASING.md)
- [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Changelog](CHANGELOG.md)

## Credits and licence

MIT, see [LICENSE](LICENSE). The MTP engine comes from
[OpenMTP](https://github.com/ganeshrvel/openmtp) by Ganesh Rathinavel. See
[third-party notices](THIRD_PARTY_NOTICES.md).

Android is a trademark of Google LLC. OpenSend is not affiliated with Google or Apple.
