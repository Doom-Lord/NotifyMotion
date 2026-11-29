# PROGRESS

> Claude updates this file at the end of every session. Newest entry on top.

## Current status
- Phase: **2 — done** (2026-11-29). Next: **Phase 3 — Zones, tracker, pigeon defence**
- GitHub repo: https://github.com/Doom-Lord/NotifyMotion (public, GPL-3.0-or-later)
- Last working build: Phase 2 on `main` (70 tests locally; RTSP integration + C922 hardware tests skip in CI). Phase 1: CI green. Phase 0: Xcode 27.2 / macOS 27.2 (Mac mini M4), CI on `macos-latest` (Xcode 26.6 / macOS 26.7, no ANE on the runner so it logs devices=GPU,CPU)

## Phase log

### Phase 2 — Person detection & overlay (2026-11-29)
Done:
- **Letterbox** (`Sources/Detection/Letterbox.swift`): `LetterboxGeometry` = YOLOv9's letterbox exactly (round half to even, pad = round(d/2 − 0.1), colour 114), optional crop rect, maps model-input boxes back to normalised full-frame coords. `Letterboxer` (vImage): NV12 → crop → scale Y + CbCr planes → YCbCr→BGRA (BT.601/709 from the attachment, video/full range from the format) straight into the padded region of a pooled IOSurface 640×640 BGRA buffer; odd sizes go through a scratch buffer; BGRA input path for tests. Scratch/temp buffers reused.
- **YOLOPostprocess**: FP16 output (strided rows) → Float (vImage, one thread) → class max (`vDSP_vmax`) → argmax (`vDSP_maxvi`), keep if best class ∈ {person, bird} and ≥ 0.25 → class-wise greedy NMS 0.45 (max 300) → normalised boxes. `Detection` / `DetectionResult` carry what Phase 3 needs (class, score, normalised rect, feet point, frame size, arrival time, timings).
- **ModelRunner.detect(_:crop:)**: actor on its own serial dispatch queue (sync Core ML call blocks that queue, not a cooperative thread; no re-entry mid-frame; a concurrent call gets `.busy`), output written into a reused IOSurface FP16 `MLMultiArray`.
- **DetectionPipeline** (actor): reads `detectHub.frames()` (1-frame buffer = drop when busy), `DetectThrottle` (target 5 fps, 2–15, steady cadence, no burst after a stall), skips frames > 1 s old, EMA stats (pre/model/post ms, frame→boxes latency, fps, skipped, errors), first-detection + once-a-minute summary log lines. `DetectionController` (main actor) follows the detect hub when the sub-stream starts/stops (`CameraController.onDetectHubChange`).
- **Overlay**: `person 87%` boxes in green over the aspect-fit preview, drawn with reused Core Animation layers fed directly at ≤ 10 Hz (not SwiftUI state, see Decisions). **Debug overlay** toggle: birds (cyan, dashed), persons < 50 % (grey, "low score"), HUD with fps / pre · model · post ms / latency / counts / skipped / errors (1 Hz). Side panel "Detection": detect-rate stepper, debug toggle, "Seeing N people". Status bar: `detecting 5.0 fps · 12 ms`. Boxes vanish 1.5 s after the last result.
- **Settings**: `detection.fps` (clamped 2–15) and `detection.showDebugOverlay`, tolerant decoding (Phase 1 files load).
- Preview: per-frame `CMVideoFormatDescriptionMatchesImageBuffer` (reads IOSurface attachments through the kernel) replaced by a size/format check + full check every 30 frames.
- **Tools**: `tools/bench_model/` (Core ML wall p50/p95 + CPU ms per inference via `getrusage`, every compute-unit option, optional pacing). `make_stream.swift` takes an optional photo (slow pan) so the test server streams people + pigeons.
- Tests: 70 (+23): letterbox geometry vs the fixture params + camera sizes + rounding + crop mapping; postprocess on the rebuilt fixture tensor; FP16 vs Float path with padded strides; NMS; argmax; letterbox pixels (BGRA, NV12 at 1920×1080 / 640×360 / odd 1001×333, crop snapping, bad format); end to end JPEG → model → detections (BGRA and NV12); busy guard; throttle; EMA; overlay geometry/labels; detection settings.

Swift vs Python fixtures (`expected_coreml`):
| Test | Result |
|---|---|
| Raw fixture tensor → Swift postprocess (all 3 images) | same count, all matched, box Δ ≤ 1 px, score Δ ≤ 0.01 (exact in practice) |
| JPEG → vImage → Core ML (CPU) → postprocess, BGRA | people_pigeons 23/23 matched, confident (≥ 0.5) box Δ ≤ 2.25 px; +2 extra birds at 0.26–0.27. Portrait: 1/2 (missed person 0.32). Pigeon: 1/1, 0.75 px |
| Same, via NV12 (4:2:0) | people_pigeons 23/23, confident Δ ≤ 2.0 px, +5 extra birds 0.25–0.28. Portrait 2/2, 0.25 px. Pigeon 1/1, 1.25 px |
Differences are only in low-score boxes (ImageIO + vImage Lanczos vs OpenCV libjpeg + bilinear).

Benchmark (`tools/bench_model/run.sh`, Mac mini M4, macOS 27.2, 640 = bundled, 320 = `convert.py --imgsz 320` in work/, not bundled):
| Model | Units | Paced 5 fps: p50 / p95 ms | CPU ms/inference | Back to back p50 ms (CPU ms) |
|---|---|---|---|---|
| yolov9-s 640 | all (= ANE) | 9.7 / 11.4 | 4.7 | 3.0 (1.1) |
| yolov9-s 640 | cpuAndNeuralEngine | 9.6 / 11.4 | 4.7 | 3.0 (1.1) |
| yolov9-s 640 | cpuAndGPU | 23.8 / 25.7 | 17.0 | 11.0 (5.5) |
| yolov9-s 640 | cpuOnly | 45.4 / 54.0 | 61.7 | 24.4 (33.9) |
| yolov9-s 320 | all (= ANE) | 4.9 / 5.7 | 1.8 | 1.5 (0.4) |
| yolov9-s 320 | cpuAndGPU | 13.4 / 16.1 | 14.2 | 6.7 (3.6) |
| yolov9-s 320 | cpuOnly | 26.3 / 29.0 | 27.8 | 8.2 (10.0) |
Paced calls cost more than back-to-back ones (the ANE/CPU wake up for every call), so the paced column is the one that matches the app.

App CPU (% of one core, `ps` CPU-time delta over 60 s; ±2 points noise from other camera software on this Mac):
| Setup | Build | 5 detect fps |
|---|---|---|
| Test server 1920×1080 main + 640×360 sub, 10 people + pigeons | optimised (-O) | 13–16 % (2 fps ≈ 10 %, 15 fps ≈ 22 %) |
| same | Debug (-Onone) | 17.7 % (was 22.8 % before the fixes below) |
| C922 webcam 1920×1080 (detects on 1080p) | optimised | 11.8 % (4.9 fps, person in 286/286 frames, max 0.96) |
| Real camera (H.265 1920×1080 main + 640×360 sub) | Debug | 11.8 % |
Latency frame arrival → boxes: 12–13 ms (pre 0.3–2.7 / model ~10 / post 0.8–1.3 ms).

Acceptance check:
- [x] **Person boxes with % track the user on the webcam**: C922 → `person 95%` box following the owner (window capture), debug HUD 5.0 fps / 13 ms; log `person in 286 (max 0.96)` of 286 frames.
- [x] **…and on the camera**: real camera, owner logged in and walked through the view: live after 2.44 s, sub-stream 640×360 used for detection, log `person in 180 (max 0.93)` of 300 frames that minute, then 50 as they left; 0 errors. Also on the test server (people photo): 10 people boxed on the 1080p preview from 640×360 sub-stream detections (window capture).
- [x] **≥ 5 detect fps with < 25 % CPU on Apple silicon**: 5.0 fps at 11.8–16 % (table above), Debug build ≤ 17.7 %.
- [x] **Tests pass**: 70/70 (`xcodebuild test`), Release build OK.
- Also: 0 unredacted `user:pass@` in 75 min of info+debug logs after the real login (only `admin:***@`, `testuser:***@`).

### Phase 1 — Video sources & live preview (2026-11-29)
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
- [x] **Pulling the network → "Reconnecting…" → recovers**: real camera, cable pulled at ~10:36:41 → `No video for 5 s` (main + detect) → retries after 1 s, 2 s, 5 s, 10 s (`Operation timed out` while unplugged) → plugged back → `live after 0.94 s` (both streams) at attempt 5. Also on the local test server (`stall` and `down`).
- [x] **Wrong password → re-prompt**: real camera, `DESCRIBE failed: 401` → `Wrong username or password` → no retry, login sheet re-shown; correct login → `live after 0.28 s`, sub-stream re-probed and running.
- [x] **No password in logs/settings**: settings.json has no credential fields; 0 log lines with an unredacted `user:pass@` (regex over 3 h of info+debug logs); test password 0 hits over dozens of authenticated test-server sessions; re-checked after the real-camera tests (0 unredacted lines; settings.json is the only file in the container and contains no user/pass). Logs show the username (`admin:***@`), as CLAUDE.md allows.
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
- **Model input 640 with `.all` (Neural Engine); 320 not bundled; yolov9-t not needed** (Phase 2 benchmark): 640 costs 4.7 ms CPU per inference (≈ 2.4 % of a core at 5 fps). 320 would save ~3 ms CPU per inference but halves the pixels on small, far people, which is exactly what person-vs-pigeon separation needs, and would add 14 MB. The 320 conversion works (`convert.py --imgsz 320`, output `[1,84,2100]`) if a slower Mac ever needs it.
- **Overlay drawn with Core Animation layers fed directly, not SwiftUI state**: profiling showed each result invalidating SwiftUI views made AppKit re-layout the window (side-panel Form included), ~10 ms main-thread CPU per update, more than the inference. Now SwiftUI only sees counts (on change) and stats (1 Hz).
- **Postprocess in vImage/vDSP, not hand-written SIMD**: a `SIMD16<Float16>` max loop was 0.1 ms with -O but ~20 ms per frame in -Onone Debug builds, which the owner runs. Library code is fast in both (Debug 1.3 ms, -O 0.8 ms). Same reason for a `while` loop instead of `for a in 0..<n` (Range iteration is generic calls at -Onone).
- **ModelRunner runs on its own serial dispatch queue** (custom actor executor) and calls the synchronous Core ML `prediction`: the async variant needed sending a non-Sendable `MLModel` out of the actor (Swift 6 error), and a blocking call on a cooperative thread would stall other tasks.
- **Postprocess keeps everything ≥ 0.25** (fixture rule); the overlay shows persons ≥ 0.50 (= Layer 3 `minScore`), lower ones only in the debug overlay. Phase 3 filters properly.
- **No box interpolation**: boxes update at the detect rate (5 Hz) and may trail a walking person by up to 200 ms. Fine for this phase; the Phase 3 tracker could smooth.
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
- **Core ML converts the BGRA input to planar float on the CPU** (`vConvert_ARGB8888toPlanarF`, ~2 ms CPU per inference, the largest remaining detection cost) and runs a small part of the graph on CPU (BNNS). Avoiding it needs a re-converted model (e.g. FP16 multi-array input). Not worth it at 5 fps (see backlog).
- **ROI crop vs the sub-stream**: detection runs on the 640×360 sub-stream when it exists, so a zone crop (min 640 px) gains nothing there. For small far people Phase 3's ROI crop / second look needs main-stream (1920×1080) frames. `ModelRunner.detect(_:crop:)` already supports crops.
- Webcam C922 at 1920×1080 costs pre 2.6 ms (scaling 1080p planes); still the "C922 delivers 1080p" item below.
- App CPU before detection isn't isolated: Phase 1 measured 2.4 % (720p + sub, Debug, by a different method); Phase 2 measured 8 % on the 720p synthetic stream at 2 detect fps. The Release build's CPU wasn't measured directly (it needs the login sheet); the -O build stands in for it.
- A test server left over from an earlier session can still hold port 8554; start a second one with `--port 8574 --control-port 8575`.
- Debug builds aren't hardened-runtime signed (see Decisions). FFmpeg is now static, so nothing is embedded; Release is checked (5 entitlements, `runtime` flag, only system dylibs).
- C922 delivers **1920×1080** frames although the session preset is 1280×720 (log `webcam live: 1920x1080`). Harmless for the preview; Phase 2 letterboxing handles any size. If CPU matters, pick the 720p `activeFormat` explicitly.
- Snapshots must come from the main stream "nearest in time" (PRD §2.1) — `FrameHub` keeps only the latest frame; Phase 5 needs a short main-stream ring buffer.
- Camera permission (TCC) for ad-hoc builds is tied to the code signature, so a rebuilt app may ask again.
- Each sub-stream probe opens one extra RTSP session for ≤ 5 s.
- The model is valid at 640×640 only: anchors/strides are baked in at trace time. A 320 model needs a second conversion (`convert.py --imgsz 320`); benchmarked in Phase 2, not bundled (see Decisions).
- `people_pigeons` has one low-score box that moves 7.8 px between FP32 and FP16; Swift tests compare against `expected_coreml`. End to end (ImageIO + vImage vs OpenCV) only low-score boxes differ (see the Phase 2 table).
- `TabView` uses the macOS 15 `Tab` API, so the deployment target can't go below 15 without changes (fine, it's 15).
- Xcode test runs log harmless `com.apple.linkd.autoShortcut` connection errors (App Intents, not used).

## Ideas / backlog (not in current scope)
- See Phase 7 in docs/PHASES.md.
- Optional "remember username" (QUESTIONS.md Q7) — not done, default is nothing saved.
- RTSP over UDP / multicast would need `network.server`; only if a camera can't do TCP (ask first).
- Re-convert the model with an FP16 multi-array (or planar) input so Core ML skips its CPU BGRA→float conversion (~2 ms CPU per inference); the letterbox would write FP16 planes directly.
- Interpolate/track boxes between detections so the overlay follows a walking person smoothly at 25 fps.
