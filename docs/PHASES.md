# Build phases

Each phase = one Claude Code session (split if it gets long). Every phase ends with:
**PROGRESS.md updated → build + tests green → commit → push → print next-session prompt.**
Each phase must leave the app in a runnable state.

---

## Phase 0 — Foundation, repo, licence, bundled model
1. `git init`, `.gitignore` (Xcode, `*.xcodeproj`, `build/`, `.venv/`, `DerivedData`, **`samples/`** — private camera snapshots, never commit), `README.md` skeleton, `LICENSE` (GPL-3.0 unless QUESTIONS Q2 says otherwise), `THIRD_PARTY_NOTICES.md`.
2. `project.yml` (XcodeGen): app target `NotifyMotion`, test target, bundle id `com.<github-user>.NotifyMotion`, deployment target per Q1, sandbox + hardened runtime, **entitlements exactly per PERMISSIONS_AND_PRIVACY.md** (camera/usb can be present now; usage strings in Info.plist).
3. Empty SwiftUI app with main window (placeholder preview area + side panel), Settings scene, About window with licence list.
4. `tools/convert_model/`: pinned env, script that downloads `yolov9-s-converted.pt` from WongKinYiu/yolov9 release, exports to **Core ML mlpackage FP16** (try the repo's `export.py --include coreml`; fall back to `torch.jit.trace` + `coremltools.convert`), input 640×640 RGB, output raw `[1,84,N]`. Also export a tiny Python reference that runs the model on 3 test images and writes expected detections JSON → used as Swift test fixtures in Phase 2. Document SHA-256 of the .pt and the produced model.
5. Commit the `.mlpackage` into `Resources/Models/` + `coco80.txt` labels. App loads the model at launch and logs "model loaded, compute units, input shape" (proves bundling works).
6. Create the **public** GitHub repo with `gh repo create` (name per Q2), push. Add a GitHub Actions workflow (macos-latest) that runs `xcodegen` + build + test.

**Acceptance:** app launches, About shows licences, log shows model loaded from bundle, CI green, repo public with LICENSE + notices.

## Phase 1 — Video sources & live preview
1. `VideoSource` protocol, `FrameHub` (latest-frame, drop policy).
2. **WebcamSource** (AVFoundation, video only, lazy camera permission) with device picker.
3. **UVCControl**: power-line-frequency 50 Hz default on C922 (parse descriptors, SET_CUR + GET_CUR verify), re-applied on every connect; UI selector 50/60/Off with current read-back value. Unit-test descriptor parsing with a captured C922 descriptor blob.
4. **RTSPSource**: build minimal LGPL FFmpeg xcframeworks via `Vendor/FFmpeg/build.sh` (arm64 + x86_64), demux RTSP over TCP, decode via VideoToolbox (H.264 + H.265), reconnect with back-off.
5. **Login sheet** at launch for RTSP username/password (memory only, redacted logging), default URL prefilled, "Use webcam instead" button.
6. Preview view (Metal or `AVSampleBufferDisplayLayer`), aspect-fit, status bar (source, resolution, fps, state). Local Network denied → helpful message.
7. Sub-stream auto-probe for `/Streaming/Channels/102` (PRD §2.1); dual-stream plumbing (detect frames from 102, preview from 101) if found.

**Acceptance:** C922 shows flicker-free under 50 Hz lighting and read-back says 50 Hz; RTSP camera shows live within 3 s of login; pulling the network → "Reconnecting…" → recovers; wrong password → re-prompt; grep of logs/settings finds no password.

## Phase 2 — Person detection & overlay
1. `ModelRunner` (Core ML, `.all` compute units, buffer pools), letterbox preprocessing via vImage.
2. `YOLOPostprocess`: decode `[1,84,N]`, class filter person/bird, NMS, coordinate mapping. **Swift tests match the Python fixtures** from Phase 0 (boxes within 1 px, scores within 0.01).
3. Detect-FPS throttle + drop-when-busy; latency/FPS stats.
4. Overlay: boxes with `person 87%`, debug toggle showing birds.
5. Benchmark on the user's Mac: yolov9-s@640 vs @320 (and -t if needed); record in PROGRESS.md and pick defaults.

**Acceptance:** person boxes with % track the user on webcam and camera; ≥ 5 detect fps with < 25 % CPU on Apple silicon; tests pass.

## Phase 3 — Zones, tracker, pigeon defence
1. Zone editor on preview: polygon draw/edit/delete, max 2 zones, plus up to 4 ignore masks; normalised coords; persisted.
2. Tracker + all filter layers from DETECTION_AND_PIGEONS.md, each unit-tested.
3. ROI crop around zones for inference.
4. `ZoneEngine`: feet-point rule, persistence, cooldown/re-arm → `TriggerEvent`s (no sound yet: show a flashing zone + log).
5. Debug overlay with rejection reasons; "Calibrate size" helper.
6. `tools/replay` CLI/test harness over a folder of images — run it on the user's real snapshots in `samples/` (git-ignored; never commit them) and tune defaults from the results; record the per-layer reject counts in PROGRESS.md.
7. **Night/IR profile**: detect grayscale IR frames (low chroma variance, with hysteresis so it doesn't flap at dusk), switch to separate threshold/minHeight/persistence settings (defaults: threshold +0.05, persistence +1 frame). Show "Night mode" in the status bar. Tune on `samples/night/`.

**Acceptance:** walking into zone 1 fires zone-1 events only, both zones independent; a pigeon test set (user-provided or synthetic) produces 0 triggers; all filter defaults visible in Settings → Advanced (v1.1: behind a Sensitivity preset + "Show all settings").

## Phase 4 — Sounds & output devices
1. `AudioDeviceList` with live add/remove; output picker (global + optional per zone).
2. `SoundPlayer` on chosen device via AVAudioEngine; fallback + warning on device loss.
3. Sound library: the ~8 built-in alerts from PRD §5.1 generated by `tools/make_sounds/` + import (copy into container).
4. Per-zone sound, volume, all three playback modes (once / repeat N with gap / loop until Stop with safety auto-stop), Stop button + ⌘. + menu-bar Stop, test button; global mute/snooze; Arm/Disarm (⌘⇧A).
5. Wire `TriggerEvent` → sound.

**Acceptance:** each zone plays its own sound on the chosen device (test with an AirPlay or USB speaker); unplugging the device falls back; no microphone permission ever requested.

## Phase 5 — Snapshot library
1. `SnapshotStore`: annotated full-frame JPEG + crop + metadata on every sound-triggering event.
2. Library window: grid, group by day, filter by zone/date, detail view, delete/multi-delete, export via save panel.
3. "Not a person" → false-positive list (Layer 7) with management UI in Settings.
4. Retention job.

**Acceptance:** 100 simulated events → library smooth; retention prunes correctly; "Not a person" suppresses a repeated stationary FP.

## Phase 6 — Hardening & v1.0 release
1. Power assertion while armed; menu-bar extra (per Q5); keep running when window closed.
2. 24 h soak test with Instruments (Leaks/Allocations), fix leaks; frame pipeline zero-alloc steady state.
3. Settings migration test, first-run onboarding (3 steps: source → draw zones → pick sounds).
4. App icon, About, README with screenshots, setup guide, privacy statement, where data lives, how to uninstall.
5. Release build: sign (Developer ID per Q12 or ad-hoc), zip/DMG, GitHub Release v1.0.0 with notices.

**Acceptance:** clean install on a fresh user account works end to end; only the expected prompts appear (Local Network; Camera only if webcam used).

## Phase 7 — Polish backlog (pick à la carte after v1.0)
- Arm schedule (e.g. 22:00–07:00) and "away mode".
- Optional macOS notification with snapshot thumbnail (opt-in, requests permission only then).
- Zone dwell/loitering trigger; direction-of-travel trigger (entering vs leaving).
- Global keyboard shortcut to stop alarm (via `NSEvent` local monitor only — no Accessibility).
- Stats view: triggers per day, filter reject counts (prove pigeon defence works).
- Optional webhook/MQTT to Home Assistant (adds no permission beyond network.client).
- Text-to-speech announcements ("Person at the gate") as a "sound" option.
- Detect-stream (sub-stream) + preview-stream split; digital PTZ zoom in preview.
- Sparkle auto-update (opt-in), localisation.

---

## Next-session prompt template
Claude fills this in at the end of each phase:

```
Continue building NotifyMotion. Read CLAUDE.md, PROGRESS.md and docs/PHASES.md first,
then the docs relevant to this phase: <list>.
Previous phase: Phase <N-1> — <one-line summary>. Known issues to keep in mind: <list or "none">.
Now do Phase <N> — <name> exactly as described in docs/PHASES.md. Start with a short plan,
ask only blocking questions, work in small commits. When every acceptance criterion passes:
update PROGRESS.md, commit, push, and print the prompt for the next phase in a code block
using the template at the bottom of docs/PHASES.md. Do not start the next phase.
```

Generic fallback (if the prompt is lost): use the template above with `<N>` = the first
phase in PROGRESS.md that isn't marked done.
