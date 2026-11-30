# CLAUDE.md — working rules for NotifyMotion

## What this is (current state)
Native macOS app, shipped and in daily use. We are now **polishing and refactoring** — no new phases.

One camera, watched **only through SecuritySpy's RTSP re-stream** (URL with `cameraNum=` + API key)
→ on-device **YOLOv9-s** person detection (Core ML, Neural Engine) → **2 polygon zones** + up to
**4 ignore masks** → per-zone **sound** on a chosen output (once / repeat / loop until Stop), optionally
also ringing a **Tapo H200 hub siren** (LAN, HTTPS) → a **snapshot library** of events that played a sound.
Main window = the live preview only; everything else is in a **Settings window with a sidebar where each
page edits a draft and applies on Save**. Menu-bar shield, keeps running when the window closes.
No video recording, no cloud, no account, no telemetry.

> **Simplification in progress (owner-approved 2026-11-30): docs/SIMPLIFY.md is the target** — personal use,
> 1 zone + 1 line crossing, a short detection chain, Mac sound + Tapo siren, 2 entitlements. Where it differs
> from the rest of this file or the other docs, SIMPLIFY.md wins (including rules 1 and 7 for the changes it
> lists). Other docs describe the current code until each batch updates them.

**Removed on purpose — don't bring back** (old settings files are migrated away from them):
webcam / AVFoundation capture / UVC anti-flicker, direct camera or Hikvision logins, the `/102`
sub-stream probe, RTSP over UDP, the side panel, the Enlarge / "Draw Shapes" window, the separate
Settings picture.

## Tech stack (do not change without asking)
- Swift 6 (strict concurrency), SwiftUI app lifecycle, AppKit where SwiftUI can't (preview, overlays, window chrome).
- Deployment target **macOS 15**, arm64 only. Dev machine: **Mac mini M4, macOS 27.2**. GitHub: `Doom-Lord/NotifyMotion` (public, GPL-3.0-or-later; the `doomlord` login is someone else). Bundle id `com.doomlord.NotifyMotion`.
- **XcodeGen**: `project.yml` is the source of truth; `.xcodeproj` is git-ignored and regenerated.
- Video: FFmpeg `libavformat` (RTSP demux only, **statically linked**, LGPL) + VideoToolbox decode. TCP only.
- ML: `Resources/Models/yolov9-s.mlpackage` (FP16, 640×640), post-processing in Swift with vImage/vDSP.
- Audio: AVAudioEngine per output device (CoreAudio device UID). Tapo: own Swift port of the SSL-AES protocol.
- Persistence: `settings.json` (Codable, tolerant decoding, schema 4) in Application Support; snapshots = JPEGs + SwiftData index.
- Tests: Swift Testing. RTSP and Tapo integration suites skip unless their test servers run (commands below).
- `samples/` holds the owner's private camera snapshots/clips — read them, **never commit them** (git-ignored).

## Hard rules
1. **Least permissions.** Exactly 3 entitlements (sandbox, network client, user-selected read-write). Never add an entitlement, Info.plist usage string or framework that triggers a permission prompt without asking first; record why in docs/DECISIONS.md. See docs/PERMISSIONS_AND_PRIVACY.md.
2. **Credentials: memory by default, Keychain only when the user opts in, never in settings.json, diagnostics or logs.** SecuritySpy API key: memory unless the login sheet's "Remember" is ticked (off by default). Tapo password: memory unless "Remember the password in the Keychain" (on by default). Never print a URL containing credentials; log `auth=***` / `user:***@`. Tests never touch the real Keychain items (inject `MemoryPasswordStore`; the app as test host skips the remembered key and the hub, `Bundle.isUnitTestHost`).
3. **Everything bundled, LAN only.** Works with the internet unplugged.
4. **Licence compliance.** docs/LICENSING.md; every third-party file gets an entry in `THIRD_PARTY_NOTICES.md`.
5. **No recording.** Only still JPEG snapshots of events that played a sound.
6. **Main thread stays free**: capture, decode, inference, audio and snapshot rendering run off the main actor; overlays are Core Animation layers fed directly (≤ 10 Hz), not SwiftUI state.
7. **Preserve behaviour when refactoring.** docs/PRD.md describes what the app does today; a refactor must not change it. Behaviour changes only when the owner asks.
8. Small, focused commits. `xcodebuild … build` and the test suite pass before every push. Don't widen scope: ideas go to the Backlog in PROGRESS.md.

## How to work (polish / refactor sessions)
1. Read this file and PROGRESS.md. Open other docs only when the task touches their area (map below).
2. Short plan first; ask only blocking questions.
3. Small commits, build + tests green, push.
4. Update docs **only where the task changed something**: PRD.md (behaviour), ARCHITECTURE.md (structure), DECISIONS.md (a new non-obvious choice), PROGRESS.md (status, known issues, backlog, one line under Recent changes — keep the last 10).
5. Say what you could not check by eye in the app (the owner often runs his own Debug build on the real camera — don't start a second instance against it without asking).
6. Releases (DMG / GitHub release) only when the owner asks: `tools/release/README.md`.

## Docs map — read only when relevant
| Doc | Read when |
|---|---|
| PROGRESS.md | always (short: status, known issues, backlog, recent changes) |
| docs/SIMPLIFY.md | always while it exists (the target scope and batch plan) |
| docs/PRD.md | changing or checking user-visible behaviour |
| docs/ARCHITECTURE.md | touching module structure, threading, settings/migration, data flow |
| docs/DETECTION_AND_PIGEONS.md | detection filters, presets, tracker, zones engine, night mode |
| docs/DECISIONS.md | before undoing something that looks odd (it may be deliberate) |
| docs/PERMISSIONS_AND_PRIVACY.md | entitlements, credentials, network, data on disk |
| docs/LICENSING.md | adding/changing a third-party component or the model |
| tools/*/README.md | using that tool |

## Build, test, tools
```
xcodegen generate
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -configuration Debug -derivedDataPath build build
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -derivedDataPath build test
open build/Build/Products/Debug/NotifyMotion.app
/usr/bin/log show --last 5m --predicate 'subsystem == "com.doomlord.NotifyMotion"'   # zsh has a `log` builtin, use the full path

# Local RTSP test server: SecuritySpy-style /stream?cameraNum=0 (main) and =1 (sub) with the TEST key TESTKEY123
# (the default --url-key). Integration tests run while it is up.
(cd tools/rtsp_test_server && mkdir -p work && swift make_stream.swift h264 1280 720 25 10 work/main.264 && swift make_stream.swift h264 640 360 25 10 work/sub.264 && python3 server.py --sub work/sub.264 --url-key TESTKEY123)
# Debug only: skip the login sheet (session only; settings.json keeps the real camera)
NOTIFYMOTION_DEBUG_RTSP_URL='rtsp://127.0.0.1:8554/stream?cameraNum=0&auth=TESTKEY123' NOTIFYMOTION_DEBUG_DETECT_URL='rtsp://127.0.0.1:8554/stream?cameraNum=1' build/Build/Products/Debug/NotifyMotion.app/Contents/MacOS/NotifyMotion
# Test clip with people + pigeons: add a photo as the 7th make_stream argument
(cd tools/rtsp_test_server && swift make_stream.swift h264 1920 1080 25 10 work/people_main.264 ../../Tests/Fixtures/images/people_pigeons.jpg && swift make_stream.swift h264 640 360 25 10 work/people_sub.264 ../../Tests/Fixtures/images/people_pigeons.jpg && python3 server.py --main work/people_main.264 --sub work/people_sub.264 --url-key TESTKEY123)
# A real recording: make_stream's optional video argument, e.g. ../../samples/people/<clip>.m4v; second server: --port 8574 --control-port 8575
python3 tools/tapo_test_hub/server.py                     # fake H200 on https://127.0.0.1:8443 (TEST password testpass, --md5 = older firmware)
swift tools/fake_speaker/fake_speaker.swift add|remove    # "NM Test Speaker" aggregate output: unplug/replug without hardware
tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people   # detection chain over images/clips, per-layer rejects
tools/replay/run.sh --whole-frame samples/pigeons          # --set key=value, --verbose, --dump <dir>
tools/bench_model/run.sh Resources/Models/yolov9-s.mlpackage --fps 5
tools/convert_model/convert.sh                            # only to regenerate the model + test fixtures (python3.12)
Vendor/FFmpeg/build.sh                                    # only to rebuild the static FFmpeg.xcframework
swift tools/make_sounds/make_sounds.swift Resources/Sounds   # only to regenerate the 7 built-in tones
tools/release/make_release.sh                             # only when the owner asks for a release
```
Debug extras: ⌥⌘⇧E = simulate 100 snapshot events; `NOTIFYMOTION_DEBUG_HANGS=1` logs main-thread stalls > 100 ms.
Snapshots live in `~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/Snapshots/`.
Release builds get hardened runtime; ad-hoc Debug builds don't (needed to inject the test bundle).
CPU: Debug is -Onone, so keep per-pixel/per-anchor loops in vImage/vDSP. Measure optimised code by building into a scratch derived-data folder with `SWIFT_OPTIMIZATION_LEVEL=-O`; measure app CPU with `ps -o time=` deltas over ≥ 60 s (this Mac runs other camera software: ±2 points of noise).

## Repo layout
```
App/                 SwiftUI app: windows, Settings pages + chrome, controllers (Camera, Detection, Sound, Library, Tapo), overlays
Sources/Capture/     RTSPSource, VideoDecoder, AnnexB, FrameHub, RTSPURL (SecuritySpy URL rules, redaction)
Sources/Detection/   ModelRunner, Letterbox, YOLOPostprocess, PersonFilter, Tracker, Regions (ROI, second look, night), DetectionEngine, FrameProcessor, DetectionPipeline
Sources/Zones/       Zone, Geometry, PolygonEditor, ZoneEngine
Sources/Audio/       AudioDeviceList, SoundPlayer, SoundLibrary, AlarmPolicy, TapoProtocol, TapoHubClient
Sources/Library/     SnapshotStore, SnapshotModel, SnapshotRenderer, Retention
Sources/Settings/    AppSettings (+ migration), FilterSettings, SoundSettings, LibrarySettings, TapoSettings, SettingsDraft, SettingsPages, TolerantDecoding
Sources/Support/     Log, PasswordStore (Keychain), PowerAssertion, ThirdPartyComponents
Resources/           Models/ (yolov9-s.mlpackage, coco80.txt), Sounds/ (7 tones)
Vendor/FFmpeg/       static LGPL xcframework + build script
Tests/               Swift Testing suites + Fixtures/ (CC0 images, model outputs, settings files per schema)
tools/               convert_model, bench_model, replay, rtsp_test_server, tapo_test_hub, fake_speaker, make_sounds, make_icon, release
docs/                PRD, ARCHITECTURE, DETECTION_AND_PIGEONS, DECISIONS, PERMISSIONS_AND_PRIVACY, LICENSING, images/
```
