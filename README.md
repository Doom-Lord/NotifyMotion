# NotifyMotion

A small, private macOS app that watches **one camera** (an RTSP IP camera, or a USB
webcam for testing), runs a bundled **YOLOv9** person detector fully on-device, and plays
a sound you choose, on the speaker you choose, when a **person** (not a pigeon) walks
into one of two zones you draw. It keeps still JPEG snapshots of the events that played a
sound. It does no video recording, uses no cloud and needs no account.

> **Status:** early development, Phase 0 (foundation). See [PROGRESS.md](PROGRESS.md).

## Requirements
- Apple silicon Mac, macOS 15 or later
- To build: Xcode 16+ (developed with Xcode 27.2) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build & run
```sh
xcodegen generate
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -configuration Debug -derivedDataPath build build
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -derivedDataPath build test
open build/Build/Products/Debug/NotifyMotion.app
```
The Core ML model is committed in `Resources/Models/`, so building needs no Python.
To regenerate it, see [tools/convert_model/README.md](tools/convert_model/README.md).

## Privacy & permissions
- Runs in the App Sandbox with Hardened Runtime and only the entitlements listed in
  [docs/PERMISSIONS_AND_PRIVACY.md](docs/PERMISSIONS_AND_PRIVACY.md).
- The app sends no telemetry and makes no network calls except to your camera.
  Camera credentials are kept in memory only and are never written to disk.
- Data lives in `~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/`.
  To wipe everything, quit the app and delete `~/Library/Containers/com.doomlord.NotifyMotion`.

## Licence
NotifyMotion is licensed under **GPL-3.0-or-later** (see [LICENSE](LICENSE)), because it
bundles a model derived from the GPL-3.0 [YOLOv9](https://github.com/WongKinYiu/yolov9)
weights. Third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
