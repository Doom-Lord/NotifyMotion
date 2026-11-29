# NotifyMotion

A small, private macOS app that watches **one camera** (an RTSP IP camera, or a USB
webcam for testing), runs a bundled **YOLOv9** person detector fully on-device, and plays
a sound you choose, on the speaker you choose, when a **person** (not a pigeon) walks
into one of two zones you draw. It keeps still JPEG snapshots of the events that played a
sound. It does no video recording, uses no cloud and needs no account.

> **Status:** early development, Phase 2 (live person detection + overlay; zones and sounds come next). See [PROGRESS.md](PROGRESS.md).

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
FFmpeg (minimal LGPL build, RTSP demux only) is committed as `Vendor/FFmpeg/FFmpeg.xcframework`;
to rebuild it run `Vendor/FFmpeg/build.sh` (see [Vendor/FFmpeg/README.md](Vendor/FFmpeg/README.md)).

## Cameras
- **IP camera (RTSP):** at every launch NotifyMotion asks for the camera's username and password
  (default URL `rtsp://192.168.31.65:554/Streaming/Channels/101`). The login stays in memory until you quit.
  The stream runs over TCP. If the camera has a sub-stream (`…/102`), NotifyMotion finds it and
  uses it for detection while the preview shows the main stream. The first connection makes macOS
  ask for **Local Network** access; if you click "Don't Allow", turn NotifyMotion on later in
  System Settings → Privacy & Security → Local Network.
- **Webcam:** pick any camera in the side panel. macOS asks for **Camera** access the first time
  (only then). For UVC webcams such as the Logitech C922, NotifyMotion sets anti-flicker to 50 Hz
  (changeable: 50 / 60 Hz / Off) every time the camera connects and shows the value the camera reports.
  The microphone is never used.
- Testing without a camera: [tools/rtsp_test_server/](tools/rtsp_test_server/README.md).

## Detection
- YOLOv9-s runs on the Neural Engine at 5 frames per second by default (2–15, side panel →
  Detection). It uses the camera's sub-stream when there is one. Each person gets a box labelled
  like `person 87%` on the preview.
- **Debug overlay** (side panel) also shows birds, low-score boxes and the detector's speed.
- Benchmark the model on your Mac: `tools/bench_model/run.sh Resources/Models/yolov9-s.mlpackage --fps 5`.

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
