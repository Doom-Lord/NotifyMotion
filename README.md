# NotifyMotion

A small, private macOS app for personal use. It watches **one camera** through **SecuritySpy**, runs a
bundled **YOLOv9** person detector on the Mac's Neural Engine, and when a **person** (not a pigeon) steps
into **the zone** or crosses **the line** you draw, it plays a sound on the Mac and can ring a **Tapo H200
hub's siren**. Each alarm keeps a still JPEG snapshot in a library.

No video recording, no cloud, no account, no telemetry; it works with the internet unplugged. Not
distributed as a download: build it yourself.

## Requirements
- A Mac with Apple silicon, macOS 15 or later; Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- [SecuritySpy](https://www.bensoftware.com/securityspy/) with the camera added (this Mac or another on the LAN).
  NotifyMotion only reads SecuritySpy's RTSP re-stream; it never connects to the camera itself.

## Build and install
```sh
xcodegen generate
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -configuration Release -derivedDataPath build build
```
Copy `build/Build/Products/Release/NotifyMotion.app` to `/Applications`.

## Use
- **Camera**: at launch a sheet asks for the URL from SecuritySpy's **Window → URL Generator** (H.264 RTSP,
  no audio, Authentication type "API key"). The key stays in memory unless you tick **Remember the API key
  in the Keychain**. SecuritySpy on another Mac → allow **Local Network** once.
- **Settings** (⌘,): General, Camera, **Detection** (Zone | Line | Detector: draw and tune the zone and the
  line, confidence, second look, detect rate, debug overlay), **Alarm** (Zone | Line | General: tone, volume,
  output, Play once / Loop until Stop, the Tapo hub), Snapshots (retention).
- **Arm / Disarm, Mute, Stop** from the title bar, the menu-bar shield or the Alarm menu. Closing the window
  keeps it watching; quit from the menu-bar shield or ⌘Q.
- **Snapshot Library** (⌘L): events by day, filter by trigger and date, large view, delete.
- How detection decides: [docs/DETECTION_AND_PIGEONS.md](docs/DETECTION_AND_PIGEONS.md).

## Privacy and data
- Network: only the SecuritySpy address you enter (RTSP over TCP) and, if set up, your Tapo hub (HTTPS on the LAN).
- App Sandbox with two entitlements (sandbox, network client); the only prompt is Local Network.
  Details: [docs/PERMISSIONS_AND_PRIVACY.md](docs/PERMISSIONS_AND_PRIVACY.md).
- The API key and the Tapo password are in memory or, if you choose, the Keychain; never in a file or a log.
- Everything else is in `~/Library/Containers/com.doomlord.NotifyMotion/` (`settings.json`, `Snapshots/`).
  To uninstall: turn off Start at login, quit, delete the app and that folder, and
  `security delete-generic-password -s com.doomlord.NotifyMotion.camera` / `….tapo` if you used Remember.

## Development
Tests: `xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -derivedDataPath build test`.
Working rules, test servers and tools: [CLAUDE.md](CLAUDE.md), [PROGRESS.md](PROGRESS.md), [docs/](docs/), [tools/](tools/).

## Licence
**GPL-3.0-or-later** (see [LICENSE](LICENSE)), because it bundles a model derived from the GPL-3.0
[YOLOv9](https://github.com/WongKinYiu/yolov9) weights. Third-party components (YOLOv9, COCO labels, FFmpeg
under LGPL-2.1+) are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and in the app's About window.
