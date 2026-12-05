# CLAUDE.md — working rules for NotifyMotion

## What this is (current state)
Native macOS app for **personal use**, in daily use on the owner's Mac. We are **polishing and refactoring** — no new phases.
The repo stays public (GPL), but nothing is distributed: the owner builds Release and copies it to /Applications.

One camera, watched **only through SecuritySpy's RTSP re-stream** (one URL with `cameraNum=` + `auth=<resource token>`, saved in settings.json)
→ on-device **YOLOv9-s** person detection (Core ML, Neural Engine) → **one polygon zone** (feet inside) and
**one crossing line** (Both / A→B / B→A) → a short chain: score ≥ 0.50 → **second look** ≥ 0.60 on a full-res
crop → cooldown → per-trigger **built-in tone** on a chosen output (Play once / Play twice / Loop until Stop)
→ a **snapshot library** of events that played a sound.
Main window = the live preview only (drawing pauses while it is hidden); everything else is in a **Settings
window with a sidebar where each page edits a draft and applies on Save** (Detection and Alarm have
Zone | Line tabs). Menu-bar shield, keeps running when the window closes.
No video recording, no cloud, no account, no telemetry.

**Removed on purpose — don't bring back** (old settings files are converted away from them; tag `pre-simplify`
has the old code): webcam / AVFoundation capture / UVC anti-flicker, direct camera or Hikvision logins, the `/102`
sub-stream probe and the detect-stream URL, RTSP over UDP, the side panel, the Enlarge / "Draw Shapes" window,
the separate Settings picture; the second zone, ignore masks, size/shape filters, bird veto, persistence,
"Not a person", night profile, Sensitivity presets, the Advanced page; sound import, spoken alerts, "repeat N",
snapshot Export, Export Diagnostics and the file entitlement; the Getting Started guide; release/DMG tooling;
the Tapo H200 hub siren (2026-11-30: its DHCP address changed and the owner uses speakers only; old
settings drop the `tapo` block); the Keychain (opt-in key storage, 2026-11-30: the URL with its token is in
settings.json now) and its one-time migration (2026-12-01: an old `rememberLogin` is ignored, the login sheet asks).

## Tech stack (do not change without asking)
- Swift 6 (strict concurrency), SwiftUI app lifecycle, AppKit where SwiftUI can't (preview, overlays, window chrome).
- Deployment target **macOS 15**; Release is universal (arm64 + x86_64, build with `-destination 'generic/platform=macOS'`), Debug builds the active arch. Dev machine: **Mac mini M4, macOS 27.2**. GitHub: `Doom-Lord/NotifyMotion` (public, GPL-3.0-or-later; the `doomlord` login is someone else). Bundle id `com.doomlord.NotifyMotion`.
- **XcodeGen**: `project.yml` is the source of truth; `.xcodeproj` is git-ignored and regenerated.
- Video: FFmpeg `libavformat` (RTSP demux only, **statically linked**, LGPL) + VideoToolbox decode. TCP only.
- ML: `Resources/Models/yolov9-s.mlpackage` (FP16, 640×640), post-processing in Swift with vImage/vDSP.
- Audio: AVAudioEngine per output device (CoreAudio device UID).
- Persistence: `settings.json` (Codable, tolerant decoding, schema 5) in Application Support; snapshots = JPEGs + SwiftData index.
- Tests: Swift Testing. The RTSP integration suite skips unless its test server runs (commands below).
- `samples/` holds the owner's private camera snapshots/clips — read them, **never commit them** (git-ignored).

## Hard rules
1. **Least permissions.** Exactly 2 entitlements (sandbox, network client). Never add an entitlement, Info.plist usage string or framework that triggers a permission prompt without asking first; record why in docs/DECISIONS.md. See docs/PERMISSIONS_AND_PRIVACY.md.
2. **Credentials: the SecuritySpy token is saved in settings.json, never in logs; no Keychain.** The URL is stored whole (`rtsp.url` with `auth=<token>`, owner decision 2026-11-30, docs/DECISIONS.md); in memory the token is `RTSPSettings.key`. Never log or show it: `auth=***` / `user:***@` in log lines, About, error text and the UI (`RTSPURL.redacted`). A `user:pass@` part is never stored. Tests use temp settings files; the app as test host never connects with the saved URL (`Bundle.isUnitTestHost`).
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
5. Say what you could not check by eye in the app (the owner often runs their own Debug build on the real camera — don't start a second instance against it without asking; measuring that running process with `ps` / `footprint` is fine).
6. Releases (DMG + GitHub release) only when the owner asks; otherwise the owner builds Release and copies it to /Applications (README).

## Docs map — read only when relevant
| Doc | Read when |
|---|---|
| PROGRESS.md | always (short: status, known issues, backlog, recent changes) |
| docs/PRD.md | changing or checking user-visible behaviour |
| docs/ARCHITECTURE.md | touching module structure, threading, settings/migration, data flow |
| docs/DETECTION_AND_PIGEONS.md | the detection chain, second look, line tracker, replay results |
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

# Local RTSP test server: SecuritySpy-style /stream?cameraNum=0 with the TEST key TESTKEY123
# (the default --url-key). Integration tests run while it is up.
(cd tools/rtsp_test_server && mkdir -p work && swift make_stream.swift h264 1280 720 25 10 work/main.264 && python3 server.py --url-key TESTKEY123)
# HEVC instance for the in-band parameter-set tests
(cd tools/rtsp_test_server && swift make_stream.swift hevc 1280 720 25 10 work/main.265 && python3 server.py --port 8564 --control-port 8565 --main work/main.265 --no-sprop --url-key TESTKEY123)
# Debug only: skip the login sheet (session only; settings.json keeps the real camera)
NOTIFYMOTION_DEBUG_RTSP_URL='rtsp://127.0.0.1:8554/stream?cameraNum=0&auth=TESTKEY123' build/Build/Products/Debug/NotifyMotion.app/Contents/MacOS/NotifyMotion
# Test clip with people + pigeons: add a photo as the 7th make_stream argument
(cd tools/rtsp_test_server && swift make_stream.swift h264 1920 1080 25 10 work/people_main.264 ../../Tests/Fixtures/images/people_pigeons.jpg && python3 server.py --main work/people_main.264 --url-key TESTKEY123)
# A real recording: make_stream's optional video argument, e.g. ../../samples/people/<clip>.m4v; second server: --port 8574 --control-port 8575
swift tools/fake_speaker/fake_speaker.swift add|remove    # "NM Test Speaker" aggregate output: unplug/replug without hardware
tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people   # detection chain over images/clips, per-layer rejects
tools/replay/run.sh --whole-frame samples/pigeons          # --set key=value, --verbose, --dump <dir>
tools/bench_model/run.sh Resources/Models/yolov9-s.mlpackage --fps 5
tools/convert_model/convert.sh                            # only to regenerate the model + test fixtures (python3.12)
Vendor/FFmpeg/build.sh                                    # only to rebuild the static FFmpeg.xcframework
swift tools/make_sounds/make_sounds.swift Resources/Sounds   # only to regenerate the 7 synthesised tones (modern-buzzer.caf is the owner's file, not generated)
```
Debug extras: drop a .mp4/.m4v/.mov on the main window = play it instead of the camera (loops; right-click → Back to Camera); ⌥⌘⇧E = simulate 100 snapshot events; `NOTIFYMOTION_DEBUG_HANGS=1` logs main-thread stalls > 100 ms.
Snapshots live in `~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/Snapshots/`.
Release builds get hardened runtime; ad-hoc Debug builds don't (needed to inject the test bundle).
CPU: Debug is -Onone, so keep per-pixel/per-anchor loops in vImage/vDSP. Measure optimised code by building into a scratch derived-data folder with `SWIFT_OPTIMIZATION_LEVEL=-O`; measure app CPU with `ps -o time=` deltas over ≥ 60 s (this Mac runs other camera software: ±2 points of noise).

## Repo layout
```
App/                 SwiftUI app: windows, Settings pages + chrome, controllers (Camera, Detection, Sound, Library), overlays
Sources/Capture/     RTSPSource, VideoDecoder, AnnexB, FrameHub, RTSPURL (SecuritySpy URL rules, redaction)
Sources/Detection/   ModelRunner, Letterbox, YOLOPostprocess, Rejection, Regions (second look), DetectionEngine, FrameProcessor, DetectionPipeline, Detection
Sources/Zones/       Zone, CrossingLine, Geometry, PolygonEditor, LineEditor, ZoneState, LineState
Sources/Audio/       AudioDeviceList, SoundPlayer, SoundLibrary, AlarmPolicy
Sources/Library/     SnapshotStore, SnapshotModel, SnapshotRenderer, Retention
Sources/Settings/    AppSettings (+ migration), FilterSettings, SoundSettings, LibrarySettings, SettingsDraft, SettingsPages, TolerantDecoding
Sources/Support/     Log, PowerAssertion, ThirdPartyComponents
Resources/           Models/ (yolov9-s.mlpackage, coco80.txt), Sounds/ (8 tones)
Vendor/FFmpeg/       static LGPL xcframework + build script
Tests/               Swift Testing suites + Fixtures/ (CC0 images, model outputs, a schema 4 settings file)
tools/               convert_model, bench_model, replay, rtsp_test_server, fake_speaker, make_sounds
docs/                PRD, ARCHITECTURE, DETECTION_AND_PIGEONS, DECISIONS, PERMISSIONS_AND_PRIVACY, LICENSING
```
