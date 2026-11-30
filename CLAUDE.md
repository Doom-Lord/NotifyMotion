# CLAUDE.md — working rules for NotifyMotion

## What this is
Native macOS app. One camera, through SecuritySpy's re-stream only (no direct camera connections, no webcam) → on-device YOLOv9 person detection → two polygon
zones → per-zone sound on a chosen audio output → snapshot library of the
detections that fired a sound. No video recording. No cloud. No account.

## Tech stack (do not change without asking)
- Swift 6 (strict concurrency), SwiftUI app lifecycle, AppKit only where SwiftUI can't.
- Deployment target **macOS 15**, arm64 only. Dev/test machine: **Mac mini M4, macOS 27.2**. GitHub: `Doom-Lord/NotifyMotion` (the `doomlord` login belongs to someone else), bundle id `com.doomlord.NotifyMotion`.
- `samples/` holds the owner's private camera snapshots for tuning — read them, never commit them (git-ignored).
- Project generated with **XcodeGen** (`project.yml` is the source of truth; never hand-edit `.xcodeproj`, it is git-ignored and regenerated).
- Video: FFmpeg `libavformat` (RTSP demux only, **statically linked** — ad-hoc builds can't load embedded dylibs under library validation) + VideoToolbox (hardware decode). RTSP over TCP only (UDP would need `network.server`).
- ML: Core ML (`.mlpackage`, FP16) run via Core ML directly; post-processing (decode + NMS) in Swift with Accelerate.
- Audio: AVAudioEngine/AVAudioPlayerNode with the output AudioUnit pointed at the chosen CoreAudio device.
- Persistence: settings in a JSON file in Application Support (Codable); snapshot index in SwiftData (or SQLite) + JPEG files.
- Tests: Swift Testing (`import Testing`) for pure logic (geometry, tracker, filters, NMS, settings migration).

## Hard rules
1. **Least permissions.** Follow docs/PERMISSIONS_AND_PRIVACY.md. Never add an entitlement, Info.plist usage string or framework that triggers a new permission prompt without asking me first and recording why in PROGRESS.md.
2. **Credentials: memory by default, Keychain only when the user opts in, never in settings.json or logs.** The SecuritySpy API key (the `auth=` of its URL Generator link, taken out of the URL before it is saved) lives in memory for the app session unless the login sheet's "Remember" is ticked (off by default); the Tapo hub account password likewise unless "Remember the password in the Keychain" is on (on by default; owner-approved 2026-11-29). Remembered credentials go only into the macOS login Keychain (`KeychainPasswordStore`), are deleted by Forget / turning Remember off, and never appear in settings.json, diagnostics, crash reports or logs. Never print a URL containing credentials; log with `auth=***` (or `user:***@`). Tests must not touch the real Keychain items (inject `MemoryPasswordStore`; the app as test host skips the remembered API key and the hub, `Bundle.isUnitTestHost`).
3. **Everything bundled.** The model ships inside the app bundle. The app must work with the network cable to the internet unplugged (LAN only).
4. **Licence compliance.** Follow docs/LICENSING.md. Every third-party file or binary gets an entry in `THIRD_PARTY_NOTICES.md`.
5. **No recording.** Only still JPEG snapshots of events that played a sound.
6. Keep the main thread free: capture, decode, inference and audio run off the main actor. UI updates are throttled (≤ 30 fps preview, ≤ 10 Hz for overlays/stats).
7. Small, focused commits with clear messages. Build must pass (`xcodebuild … build`) and tests must pass before every commit you push.
8. Don't silently widen scope. New ideas go into the "Ideas / backlog" section of PROGRESS.md.

## How to build & run (keep this section updated)
```
xcodegen generate
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -configuration Debug -derivedDataPath build build
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -derivedDataPath build test
open build/Build/Products/Debug/NotifyMotion.app   # or run from Xcode
/usr/bin/log show --last 5m --predicate 'subsystem == "com.doomlord.NotifyMotion"'   # app logs (zsh has a `log` builtin, use the full path)
tools/convert_model/convert.sh   # only to regenerate the Core ML model + test fixtures (needs python3.12)
Vendor/FFmpeg/build.sh           # only to rebuild the static LGPL FFmpeg.xcframework (~1 min)
# Local RTSP test server (H.264 + sub-stream; SecuritySpy-style /stream?cameraNum=0 (main) and =1 (sub) with the TEST key TESTKEY123,
# plus Hikvision-style paths with the test login testuser/testpass for the capture tests); integration tests run while it is up:
(cd tools/rtsp_test_server && mkdir -p work && swift make_stream.swift h264 1280 720 25 10 work/main.264 && swift make_stream.swift h264 640 360 25 10 work/sub.264 && python3 server.py --sub work/sub.264 --url-key TESTKEY123)
NOTIFYMOTION_DEBUG_RTSP_URL='rtsp://127.0.0.1:8554/stream?cameraNum=0&auth=TESTKEY123' NOTIFYMOTION_DEBUG_DETECT_URL='rtsp://127.0.0.1:8554/stream?cameraNum=1' build/Build/Products/Debug/NotifyMotion.app/Contents/MacOS/NotifyMotion   # Debug only: skip the login sheet (SecuritySpy URLs only; detect URL optional); session only, settings.json keeps the real camera
# Detection test clip (people + pigeons photo, slow pan) for the test server: add `<photo>` as 7th arg
(cd tools/rtsp_test_server && swift make_stream.swift h264 1920 1080 25 10 work/people_main.264 ../../Tests/Fixtures/images/people_pigeons.jpg && swift make_stream.swift h264 640 360 25 10 work/people_sub.264 ../../Tests/Fixtures/images/people_pigeons.jpg && python3 server.py --main work/people_main.264 --sub work/people_sub.264 --url-key TESTKEY123)
# Snapshot library (Debug only): ⌥⌘⇧E = "Simulate 100 Snapshot Events" (current frame, spread over 40 days, then retention);
# NOTIFYMOTION_DEBUG_HANGS=1 logs main-thread stalls > 100 ms. Snapshots: ~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/Snapshots/
python3 tools/tapo_test_hub/server.py   # fake Tapo H200 hub on https://127.0.0.1:8443 (TEST password testpass, `--md5` = older firmware); hub tests run while it is up; in the app enter 127.0.0.1:8443
swift tools/make_sounds/make_sounds.swift Resources/Sounds   # only to regenerate the 7 built-in alert tones (deterministic)
swift tools/fake_speaker/fake_speaker.swift add|remove        # public aggregate output "NM Test Speaker": test speaker unplug/replug without hardware
tools/bench_model/run.sh Resources/Models/yolov9-s.mlpackage --fps 5   # Core ML latency + CPU ms per inference per compute unit
# Replay the real detection chain (ROI, filters, tracker, zones, second look) over images/clips; per-layer reject counts
tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people   # zones file is git-ignored
tools/replay/run.sh --whole-frame samples/pigeons          # worst case; --set key=value overrides a filter, --verbose, --dump <dir>
# Real recording through the test server (encode with make_stream's optional video argument; work/ is git-ignored)
(cd tools/rtsp_test_server && swift make_stream.swift h264 1920 1080 25 68 work/clip_main.264 ../../samples/people/<clip>.m4v && swift make_stream.swift h264 640 360 25 68 work/clip_sub.264 ../../samples/people/<clip>.m4v && python3 server.py --port 8574 --control-port 8575 --main work/clip_main.264 --sub work/clip_sub.264 --url-key TESTKEY123)
```
Release builds (`-configuration Release`) get hardened runtime; ad-hoc Debug builds don't (Xcode default, needed so the test bundle can be injected).
CPU numbers: Debug is -Onone, so keep per-pixel/per-anchor loops in vImage/vDSP (fast in both configs). To measure optimised code with the Debug-only test URL, build into a scratch derived-data folder with `SWIFT_OPTIMIZATION_LEVEL=-O`. Measure app CPU with `ps -o time=` deltas over ≥ 60 s; this Mac runs other camera software, so expect ±2 points of noise.

## Repo layout (target)
```
NotifyMotion/
  project.yml
  App/                      # SwiftUI app, windows, views
  Sources/Capture/          # VideoSource protocol, RTSPSource, VideoDecoder, FrameHub
  Sources/Detection/        # ModelRunner, YOLOPostprocess, Tracker, Filters
  Sources/Zones/            # Zone model, polygon geometry, ZoneEngine
  Sources/Audio/            # AudioDeviceList, SoundPlayer, SoundLibrary, TapoProtocol + TapoHubClient (hub siren)
  Sources/Library/          # SnapshotStore, SnapshotModel
  Sources/Settings/         # AppSettings (Codable), migration
  Sources/Support/          # Log, PasswordStore (Keychain), PowerAssertion, ThirdPartyComponents
  Resources/Models/         # yolov9-*.mlpackage (+ labels coco80.txt)
  Resources/Sounds/         # 7 built-in alert tones (own work, CC0, tools/make_sounds)
  Vendor/FFmpeg/            # LGPL xcframeworks + build script + source pointer
  Tests/
  tools/convert_model/      # reproducible PyTorch → Core ML conversion
  docs/                     # these planning docs
  LICENSE  THIRD_PARTY_NOTICES.md  README.md  PROGRESS.md
```

## End of every phase
Update PROGRESS.md → commit → push → print the next-session prompt (template in docs/PHASES.md).
