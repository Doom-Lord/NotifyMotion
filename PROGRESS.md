# PROGRESS

> Claude updates this file at the end of every session. Newest entry on top.

## Current status
- Phase: **0 — done** (2026-11-29). Next: **Phase 1 — Video sources & live preview**
- GitHub repo: https://github.com/Doom-Lord/NotifyMotion (public, GPL-3.0-or-later)
- Last working build: Phase 0 on `main`, Xcode 27.2 / macOS 27.2 (Mac mini M4), CI green on `macos-latest` (Xcode 26.6 / macOS 26.7: 7/7 tests, the runner has no ANE so the log shows devices=GPU,CPU)

## Phase log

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
- Debug builds aren't hardened-runtime signed (see Decisions). Phase 1: test FFmpeg dylib loading in a **Release** build too.
- The model is valid at 640×640 only: anchors/strides are baked in at trace time. The 320 option in Phase 2 needs a second conversion (`convert.py --imgsz 320`) and a second bundled model.
- `people_pigeons` has one low-score box that moves 7.8 px between FP32 and FP16. Phase 2 Swift tests should compare against `expected_coreml`, not `expected_torch`, and allow for JPEG-decoder and resize differences (vImage vs OpenCV).
- `TabView` uses the macOS 15 `Tab` API, so the deployment target can't go below 15 without changes (fine, it's 15).
- Xcode test runs log harmless `com.apple.linkd.autoShortcut` connection errors (App Intents, not used).

## Ideas / backlog (not in current scope)
- See Phase 7 in docs/PHASES.md.
