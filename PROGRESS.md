# PROGRESS

> Claude updates this file at the end of every session. Newest entry on top.

## Current status
- Phase: **1 — code complete, 2 acceptance checks pending on the real camera** (2026-11-29): network-pull recovery and wrong-password re-prompt against 192.168.31.65 (both verified on the local test server, not yet on the camera). Next after that: **Phase 2 — Person detection & overlay**
- GitHub repo: https://github.com/Doom-Lord/NotifyMotion (public, GPL-3.0-or-later)
- Last working build: Phase 1 on `main`, CI green (47 tests locally; RTSP integration + C922 hardware tests skip in CI). Before: Phase 0 on `main`, Xcode 27.2 / macOS 27.2 (Mac mini M4), CI green on `macos-latest` (Xcode 26.6 / macOS 26.7: 7/7 tests, the runner has no ANE so the log shows devices=GPU,CPU)

## Phase log

### Phase 1 — Video sources & live preview (2026-11-29) — code complete, 2 checks pending
Done:
- **FFmpeg 9.1**, minimal LGPL (`Vendor/FFmpeg/build.sh`, SHA-256 pinned, fails unless configure says LGPL): rtsp/rtp/sdp demuxers, tcp/udp/rtp protocols, h264/hevc parsers, nothing else. Packaged as one **static** universal `FFmpeg.xcframework` (7 MB in git; adds ~0.3 MB to the app after dead-stripping). Added to THIRD_PARTY_NOTICES.md + About (test checks both). Version logged at launch.
- **Capture core** (`Sources/Capture/`): `Frame`, `VideoSource` (sink-based: sources publish into a `FrameHub`), `FrameHub` (latest-frame, observers + 1-frame `AsyncStream` = drop when busy, FPS meter), Annex-B → AVCC + VPS/SPS/PPS tracking, `RTSPCredentials` (memory-only, every description redacted), credential injection with percent-encoding, `user:***@` redaction, sub-stream URL guess, back-off 1/2/5/10/30 s.
- **WebcamSource**: AVCaptureSession video only, 420v, lazy camera permission, unplug/replug + runtime-error restart. **UVCControl** (IOKit): uniqueID → IOUSBHostDevice (location+VID/PID), parses the config descriptor for VC interface + Processing Unit, SET_CUR/GET_CUR power-line frequency on endpoint 0 **without opening the device**; applied on every connect and re-checked 1.5 s after stream start.
- **RTSPSource**: own thread, TCP interleaved, video track only, VideoToolbox H.264/H.265 (SDP or in-band parameter sets, rebuilt on change), interrupt-callback deadlines (5 s open / 5 s silence), back-off, auth handling, Local Network denial via `NWPath.unsatisfiedReason`, FFmpeg logs → os.Logger redacted. One-shot `probe` for the sub-stream.
- **UI**: login sheet each launch (URL prefilled, "Use webcam instead"), `AVSampleBufferDisplayLayer` preview (aspect-fit, ≤ 30 fps, drops), banners for connecting/reconnecting/failed with System Settings buttons, side panel (source picker, webcam picker, anti-flicker 50/60/Off + read-back, sub-stream toggle + status), status bar (source, state, res, fps, detect stream res/fps), Settings → Camera (main/detect URLs, logins stripped before saving).
- **Dual stream**: after the main stream is live, probe `…/102` (5 s). If found and "Use sub-stream for detection" is on (default), a second RTSPSource feeds `CameraController.detectHub`; otherwise detection uses the preview hub.
- **AppSettings** v1 (JSON, atomic, tolerant decoding, sanitised: no credential fields, URLs stripped of userinfo).
- **Test tooling**: `tools/rtsp_test_server/` (VideoToolbox clip generator + stdlib Python RTSP server: Digest auth with test login, H.264/H.265, 101/102, stall/down/drop control port). `Tests/RTSPIntegrationTests.swift` runs when it's up. Debug-only `NOTIFYMOTION_DEBUG_RTSP_URL` skips the login sheet (compiled out of Release; checked with `strings`).
- Tests: 47 (Swift Testing): FrameHub/RateMeter, URLs/redaction/credentials, Annex-B, settings, UVC parser on the real C922 descriptor, C922 hardware set/read-back (skips without the camera), 8 RTSP integration tests.

Acceptance check:
- [x] **C922 50 Hz**: log `uvc: anti-flicker SET_CUR 50 Hz → GET_CUR 50 Hz (connect)` and `still 50 Hz (after stream start)`; owner confirmed no flicker under room lights, 60 Hz shows bands.
- [x] **RTSP live within 3 s of login**: real camera (H.265 main, 192.168.31.65) `live after 0.30–0.36 s`; sub-stream 102 found (640×360 H.265) and running as detect stream.
- [ ] **Pulling the network → "Reconnecting…" → recovers**: passes on the local test server (`stall`: reconnecting after 5 s, live again when data resumes; `down`: back-off 1 s, 2 s, then recovers). **Not yet seen on the real camera in the logs** — owner will redo it.
- [ ] **Wrong password → re-prompt**: passes on the local test server (fails at once, no retries, sheet re-shown). **Not yet seen on the real camera in the logs** — owner will redo it.
- [x] **No password in logs/settings**: settings.json has no credential fields; 0 log lines with an unredacted `user:pass@` (regex over 3 h of info+debug logs); test password 0 hits. The hidden-input grep for the real camera password (README command in the session) is still to be run by the owner.
- Also seen: Local Network denied on the first connect → "Local Network access is off" screen; after allowing, Try Again connected.

Numbers: app CPU ≈ 2.4 % (Debug, M4) with main 1280×720 + sub 640×360 at 25 fps decoding and the preview showing (test server).

### Phase 0 — Foundation, repo, licence, bundled model (2026-11-29)
Done:
- Repo: `.gitignore` (Xcode, `*.xcodeproj`, `build/`, `.venv/`, DerivedData, **`samples/`**, `START_HERE.md`), `README.md`, `LICENSE` (GPL-3.0 full text), `THIRD_PARTY_NOTICES.md`.
- `project.yml` (XcodeGen): app + Swift Testing unit-test target, bundle id `com.doomlord.NotifyMotion`, macOS 15, arm64, Swift 6 strict concurrency, App Sandbox + Hardened Runtime. Entitlements exactly: app-sandbox, network.client, device.camera, device.usb, files.user-selected.read-only. Info.plist: `NSCameraUsageDescription`, `NSLocalNetworkUsageDescription` (text from PERMISSIONS_AND_PRIVACY.md).
- SwiftUI shell: main window (black preview placeholder, side panel with Zones/Sound placeholders, status bar showing model state), Settings (General placeholder, Advanced shows model info), About window (version, licence, component list with licences + links, full GPL text). Every Swift file has an SPDX header.
- `tools/convert_model/`: `convert.sh` does everything reproducibly. It sets up a Python 3.12 venv (pinned `requirements.txt` + `requirements.lock.txt`), checks out WongKinYiu/yolov9 at a pinned commit, downloads `yolov9-s-converted.pt` and verifies its SHA-256, then runs `convert.py` (trace → coremltools ML Program, FP16, 640×640 RGB image input with 1/255 scaling inside the model, raw `[1,84,8400]` output). `prepare_fixture_images.py` downloads 3 CC0 Wikimedia photos and makes small copies with EXIF stripped. `reference.py` runs PyTorch (FP32) and Core ML (FP16) on them and writes `Tests/Fixtures/yolov9-s_expected.json` (letterbox params, expected detections, sparse raw output columns). Checksums are in `tools/convert_model/CHECKSUMS.md`.
- Model committed: `Resources/Models/yolov9-s.mlpackage` (14 MB) + `coco80.txt`. Xcode compiles it to `yolov9-s.mlmodelc` in the bundle. The `ModelRunner` actor loads it at launch off the main actor and logs, e.g.:
  `model loaded from bundle: yolov9-s input=image 640x640 output=output 1x84x8400 computeUnits=all devices=ANE,GPU,CPU labels=80 loadTime=1.03s`
- Tests (7, Swift Testing): labels = COCO-80 (person=0, bird=14), label parsing, compiled model in bundle, model loads with expected I/O shape, fixtures bundled with tests, LICENSE/notices in bundle, About lists the GPL model.
- CI: `.github/workflows/ci.yml` on `macos-latest`: xcodegen → Debug build → test → Release build, then a check that the signed entitlements are **exactly** the documented five.

Acceptance check:
- [x] App launches (sandboxed Release build, ad-hoc signed, hardened runtime).
- [x] About shows the licences (YOLOv9 GPL-3.0, COCO labels CC BY 4.0, full GPL text). Content verified by tests and code. The owner has not yet looked at the window on screen.
- [x] Log shows the model loaded from the bundle (line above, from `/usr/bin/log show`).
- [x] CI green.
- [x] Repo public with LICENSE + THIRD_PARTY_NOTICES.md.

Reference results (Core ML FP16 vs PyTorch FP32, same detections on all 3 images):
| Image | Detections (person/bird, conf ≥ 0.25) | Max box Δ | Max score Δ |
|---|---|---|---|
| people_pigeons (1280×960) | 23 (10 person, 13 bird) | 7.8 px (a low-score box) | 0.020 |
| pedestrians_portrait (720×1280) | 2 person | 0.4 px | 0.006 |
| pigeon_only (1280×960) | 1 bird (0.96) | 0.4 px | 0.001 |

## Decisions made (and why)
- **FFmpeg statically linked** (2026-11-29, asked the owner): the hardened ad-hoc Release build refused the embedded FFmpeg dylibs ("mapping process and mapped file (non-platform) have different Team IDs"; this Mac has no signing identity). Alternatives were `cs.disable-library-validation` or no hardened runtime. Static keeps library validation; LGPL §6 relinking is covered by the public GPL source + `build.sh` (Vendor/FFmpeg/README.md). LICENSING.md updated.
- **RTSP over TCP only, UDP option dropped**: in the sandbox FFmpeg's RTP `bind()` fails ("Operation not permitted") without `network.server`, which PERMISSIONS_AND_PRIVACY.md excludes. TCP is the PRD default anyway. PRD/ARCHITECTURE note it.
- **Wrong password → login sheet at once** when the credentials never worked in this session (instead of 3 retries): Hikvision cameras lock accounts after a few bad logins. A session that was already working gets the PRD's 3 tries (camera rebooting).
- **`VideoSource` is sink-based** (publishes into a `FrameHub` + state callback) instead of exposing its own `AsyncStream`, so preview and detection share one decode. ARCHITECTURE.md updated.
- **Frames are NV12 (420v)** from both sources (cheapest for VideoToolbox/AVFoundation and the display layer). Phase 2 converts during letterboxing.
- **UVC requests without opening the device**: `DeviceRequestTO` on the IOUSBDeviceInterface650 works on macOS 27 inside the sandbox with only `device.usb`, and doesn't disturb the system UVC driver.
- **No `.textContentType(.username/.password)`** on the login fields, so macOS AutoFill doesn't offer to save the camera password.
- **Test credentials** for the local server are `testuser`/`testpass` (in `tools/rtsp_test_server/server.py` and the tests); they are not a camera login.
- **GitHub owner `Doom-Lord`, not `doomlord`** (2026-11-29, asked the owner): the `doomlord` login belongs to a different GitHub user (`DooMLoRD`); `gh` is logged in as `Doom-Lord`. Bundle id stays `com.doomlord.NotifyMotion`.
- **Custom trace + `coremltools.convert` instead of the repo's `export.py --include coreml`**: export.py only writes a legacy NeuralNetwork `.mlmodel` using the old quantization API. We need an FP16 ML Program `.mlpackage`. This is the fallback PHASES.md allows.
- **Model scales pixels by 1/255 internally** (ImageType scale), so Swift passes a 640×640 RGB `CVPixelBuffer` directly with no float conversion.
- **Pinned torch 2.7.0 / torchvision 0.22.0 / coremltools 9.0 / numpy 2.2.6, Python 3.12**: 2.7.0 is the newest torch that coremltools 9.0 is tested with. The system Python 3.15 has no torch wheels, so the script uses Homebrew python3.12. `setuptools<81` is pinned because the YOLOv9 code imports `pkg_resources`. No `uv` (not installed); plain venv + requirements.txt.
- **Reproducibility = `weight.bin` hash**: coremltools writes random identifiers into `Manifest.json`/`model.mlmodel`, so only `weight.bin` is byte-identical between runs (verified twice).
- **Fixture images are public CC0 Wikimedia photos, not `samples/`**: the owner's snapshots stay private. The photos were picked to cover people + pigeons, a portrait-aspect letterbox, and a bird-only negative.
- **Fixture postprocess rule**: best class per anchor (argmax over all 80), keep if ≥ 0.25 and class ∈ {person, bird}, class-wise NMS IoU 0.45. This is YOLO's own `non_max_suppression(classes=…)` behaviour. Phase 2 Swift must do the same.
- **Hardened runtime on Release only**: Xcode skips the runtime flag for ad-hoc Debug signing. Forcing it made library validation reject the ad-hoc test bundle ("different Team IDs"). The fix would be `cs.disable-library-validation`, which is not allowed without asking, so Debug keeps Xcode's default. Release is checked: `flags=0x10002(adhoc,runtime)`, the 5 entitlements, no `get-task-allow` (`CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` for Release).
- **`files.user-selected.read-write` not added yet**: only needed for "Export snapshots…" (Phase 5). Add it then.
- **`START_HERE.md` git-ignored**: it is a local kickoff note with a local home-folder path, and it is not in the target repo layout.
- Defaults used for unanswered questions: Q5 (menu bar), Q6 (output device), Q7 (credentials), Q8 (retention), Q11 (arming), Q12 (no Developer ID → ad-hoc signing). They matter in later phases.

## Known issues / tech debt
- Debug builds aren't hardened-runtime signed (see Decisions). FFmpeg is now static, so nothing is embedded; Release is checked (5 entitlements, `runtime` flag, only system dylibs).
- C922 delivers **1920×1080** frames although the session preset is 1280×720 (log `webcam live: 1920x1080`). Harmless for the preview; Phase 2 letterboxing handles any size. If CPU matters, pick the 720p `activeFormat` explicitly.
- Snapshots must come from the main stream "nearest in time" (PRD §2.1) — `FrameHub` keeps only the latest frame; Phase 5 needs a short main-stream ring buffer.
- Camera permission (TCC) for ad-hoc builds is tied to the code signature, so a rebuilt app may ask again.
- Each sub-stream probe opens one extra RTSP session for ≤ 5 s.
- The model is valid at 640×640 only: anchors/strides are baked in at trace time. The 320 option in Phase 2 needs a second conversion (`convert.py --imgsz 320`) and a second bundled model.
- `people_pigeons` has one low-score box that moves 7.8 px between FP32 and FP16. Phase 2 Swift tests should compare against `expected_coreml`, not `expected_torch`, and allow for JPEG-decoder and resize differences (vImage vs OpenCV).
- `TabView` uses the macOS 15 `Tab` API, so the deployment target can't go below 15 without changes (fine, it's 15).
- Xcode test runs log harmless `com.apple.linkd.autoShortcut` connection errors (App Intents, not used).

## Ideas / backlog (not in current scope)
- See Phase 7 in docs/PHASES.md.
- Optional "remember username" (QUESTIONS.md Q7) — not done, default is nothing saved.
- RTSP over UDP / multicast would need `network.server`; only if a camera can't do TCP (ask first).
