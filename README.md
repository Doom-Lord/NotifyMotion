# NotifyMotion

A small, private macOS app for personal use. It watches **one camera** through **SecuritySpy**, runs a
bundled **YOLOv9** person detector on the Mac's Neural Engine, and when a **person** (not a pigeon) steps
into **the zone** or crosses **the line** you draw, it plays a sound on the Mac's speakers or a
connected speaker. Each alarm keeps a still JPEG snapshot in a library.

No video recording, no cloud, no account, no telemetry; it works with the internet unplugged.

## Download
The latest DMG is on the [Releases page](https://github.com/Doom-Lord/NotifyMotion/releases/latest)
(macOS 15 or later). Open it and drag NotifyMotion to Applications. The app is ad-hoc signed
and not notarised: the first time, open it once, click Done, then System Settings → Privacy & Security →
**Open Anyway** (or `xattr -dr com.apple.quarantine /Applications/NotifyMotion.app`). Check the download with
`shasum -a 256` against the release's `SHA256SUMS.txt`. Or build it yourself (below).

## Requirements
- A Mac with macOS 15 or later, Apple silicon or Intel (one universal app; on Intel the detector runs on the CPU/GPU, so it uses noticeably more CPU); to build: Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- [SecuritySpy](https://www.bensoftware.com/securityspy/) with the camera added (this Mac or another on the LAN).
  NotifyMotion only reads SecuritySpy's RTSP re-stream; it never connects to the camera itself.

## Build and install
```sh
xcodegen generate
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build build
```
Copy `build/Build/Products/Release/NotifyMotion.app` to `/Applications`. The generic destination makes it universal (Apple silicon + Intel); without it `xcodebuild` builds only for this Mac's chip.

## Use
- **Camera**: on first launch a sheet asks for the URL from SecuritySpy's **Window → URL Generator** (H.264 RTSP,
  no audio, a resource token or API key; paste the whole Result, `auth=` included). It is saved, so later
  launches connect at once; the sheet comes back only if SecuritySpy rejects the token. To change it, paste a
  new link in Settings → Camera. SecuritySpy on another Mac → allow **Local Network** once.
- **Settings** (⌘,): General, Camera, **Detection** (Zone | Line | Detector: draw and tune the zone and the
  line, when the zone counts — Feet inside / Legs inside / Any overlap —, re-arm when empty, line direction,
  confidence, second look, detect rate, debug overlay), **Alarm** (Zone | Line | General: one of 8 built-in
  tones, volume, output, Play once / Play twice / Loop until Stop), Snapshots (retention).
- Detection always runs on the whole camera picture; after a trigger the title bar shows a "Zone N s" /
  "Line N s" countdown until it can fire again.
- **Arm / Disarm, Mute, Stop** from the title bar, the menu-bar shield or the Alarm menu. Closing the window
  keeps it watching; quit from the menu-bar shield or ⌘Q.
- **Snapshot Library** (⌘L): events by day, filter by trigger and date, large view, delete.
- How detection decides: [docs/DETECTION_AND_PIGEONS.md](docs/DETECTION_AND_PIGEONS.md).

## Privacy and data
- Network: only the SecuritySpy address you enter (RTSP over TCP).
- App Sandbox with two entitlements (sandbox, network client); the only prompt is Local Network.
  Details: [docs/PERMISSIONS_AND_PRIVACY.md](docs/PERMISSIONS_AND_PRIVACY.md).
- The SecuritySpy URL is saved in `settings.json` with its token (use a resource token scoped to the stream);
  the token is never logged (`auth=***`).
- Everything else is in `~/Library/Containers/com.doomlord.NotifyMotion/` (`settings.json`, `Snapshots/`).
  To uninstall: turn off Start at login, quit, delete the app and that folder.

## Development
Tests: `xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -derivedDataPath build test`.
Working rules, test servers and tools: [CLAUDE.md](CLAUDE.md), [PROGRESS.md](PROGRESS.md), [docs/](docs/), [tools/](tools/).

## Licence
**GPL-3.0-or-later** (see [LICENSE](LICENSE)), because it bundles a model derived from the GPL-3.0
[YOLOv9](https://github.com/WongKinYiu/yolov9) weights. Third-party components (YOLOv9, COCO labels, FFmpeg
under LGPL-2.1+) are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and in the app's About window.
