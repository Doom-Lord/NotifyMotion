# PROGRESS

> Short and current. Update at the end of a session only where something changed.
> Full history (phases 0–6, v1.1 redesign, webcam/SecuritySpy changes): `git log` and
> `git show e36cefe:PROGRESS.md` (the last full version).

## Status
- Working app on `main`, in daily use on the owner's Mac (SecuritySpy, 1 zone, 5 detect fps, armed).
- **Next: simplification** to the scope in docs/SIMPLIFY.md (personal use, 1 zone + 1 line, short detection chain, Mac + Tapo alarm). Batches 0–4 done (baseline below; one zone + short chain, settings schema 5; line crossing; alarm + 2 entitlements; one stream + preview pause); Batch 5 (personal-use cleanup) next, after the owner's check.
- Mode: **polish and refactor**. Released **v1.0.0** (build 9) on GitHub 2026-11-30; new releases only when the owner asks (`tools/release/README.md`).
- Tests: 219 in 46 suites (RTSP + Tapo integration suites skip without their test servers). CI: `.github/workflows/ci.yml` (macos-latest, no Neural Engine → CPU limits in `SteadyStateTests`).

## Simplification baseline (Batch 0, 2026-11-30, tag `pre-simplify` = 87b9be8)
- Tests: 228 in 45 suites, all pass with the RTSP + Tapo test servers up (15 skip without them).
- CPU, owner's **Debug build launched from Xcode** (under the debugger), armed, live SecuritySpy camera, 5 detect fps,
  debug overlay on, `ps -o time=` deltas over 300 s: **11.7 %** with the main window open (10.5–13.7 per minute),
  **9.2 %** with it closed (8.9–9.7). Compare later runs on the same kind of build.
- Memory (`footprint`): 109 MB one minute after launch → 140 MB after 5 min open → 129 MB after 5 min closed.
- Settings backup: `settings.pre-simplify.json` next to `settings.json` in the container.

## Batch 4 measurement (2026-11-30, a1a324f) — NOT the same setup as the baseline
- Debug build from `build/` launched **from the shell** (no debugger), **local RTSP test server**, a plain 1920×1080
  **25 fps** H.264 clip (no people: no second looks, no triggers), armed, 5 detect fps, debug overlay on, the only
  NotifyMotion running; `ps -o time=` deltas over 300 s.
- CPU: **10.1 %** window open and in front (10.0–10.2 per minute), **8.2 %** window closed (8.2 every minute).
  Detection stayed at 5.0/5 fps while closed; the log shows the preview pausing/resuming on hide/show.
- Memory (`footprint`): 70 MB ~30 s after launch → 75 MB after 5 min open → 76 MB after 5 min closed
  (baseline 109 → 140 → 129 MB; the 0.4 s frame ring is gone).
- Not comparable 1:1 with the baseline (debugger, live camera at 15 fps per its URL, people in the picture). Owner to
  re-measure on their own Xcode build on the camera for a like-for-like number.

## Known issues
- **CoreAudio listener leak**: `leaks` grows ~150 small blocks (≈ 10 KB) per 45 min, CoreAudio `ListenerBinding`s from AVAudioEngine start/stop (engines stop after 30 s idle). Harmless in size; could keep/reuse the engine.
- **Frame pipeline not allocation-free**: vImage scalers allocate 4 transient shear buffers per inference (second looks included); footprint is flat. `SteadyStateTests` guards it with a small margin (process-wide counter, can flake under load).
- **Sheet animations pause main-queue work ~250 ms** (Library large view, login sheet): a trigger then sounds up to 0.25 s later.
- **People behind the gate bars** score 0.3–0.7 frame to frame; may need the zone's confidence override.
- **No real IR sample yet** in `samples/night/` (no night profile any more: the same chain runs at night).
- **Core ML converts BGRA → planar float on the CPU** (~2 ms CPU per inference, the largest detection cost). Fix = re-converted model with FP16 multi-array input (Backlog).
- Snapshot ≈ 0.8–0.9 MB at 1080p (2,000 ≈ 1.7 GB).
- No real USB/Bluetooth/AirPlay speaker tested (device loss tested with `tools/fake_speaker`).
- Not yet checked by eye after the Settings redesign: dark mode, VoiceOver.
- A system framework makes a silent Accessibility TCC preflight at launch (no prompt; not our code).
- A leftover test server can hold port 8554: start another with `--port 8574 --control-port 8575`.

## Backlog (only when the owner asks)
Product:
- Fresh-account install test of the v1.0.0 DMG (the owner runs it; not done before the release).
- Arm schedule (e.g. 22:00–07:00) / away mode.
- Opt-in macOS notification with a snapshot thumbnail (asks for permission only when enabled).
- Zone dwell / loitering and direction-of-travel triggers.
- Stats view: triggers per day, per-reason reject counts.
- Optional webhook / MQTT to Home Assistant (no new permission).
- Tapo: H100 hub (KLAP over HTTP); ring only at night; per-zone siren sound; ring a Tapo camera's siren.
- Library: search by time of day; large view as its own window; 2–3 frame sequence per event.
- Replay more owner clips (moments SecuritySpy fired and NotifyMotion didn't).
- Smooth box tracking between detections; bird trails in debug.
- Keep an engine running while armed for Bluetooth speakers that clip the first half-second (measure first).
- Per-zone Test from the Alarm menu; volume preview while dragging.
- Developer ID signing + notarisation if a paid account appears; release CI job on a tag; Sparkle (opt-in); localisation.
Engineering:
- Re-convert the model with an FP16 multi-array input (skip Core ML's CPU BGRA→float).
- Remaining review cleanup: Regions crop dedup; CoreAudio `scalar<T>` helper (+ fake_speaker `/ 4`); `PolygonEditor.hitVertex` reuse; UI dedup (`ZoneColor`→`Color`, rounding helpers, About `DisclosureGroup`); `TapoController.closeClient()` reuse; test-helper consolidation (iou, bundle tokens, tempDir, polling loops).
- 24 h soak on the current build with the hub set up.

## Recent changes (last 10, newest first)
- 2026-11-30 Simplification Batch 4: one stream (detect-stream URL, probe and frame ring removed; replay detects on full frames; test server without `--sub`); preview and boxes pause while the main window is hidden; CPU/memory measured on the test server.
- 2026-11-30 Simplification Batch 3: built-in tones only, Play once / Loop until Stop (1 s gap); no import, spoken alerts, Export or Export Diagnostics; 2 entitlements; Alarm page (Zone | Line | General) replaces Sounds + Tapo Hub; Detection tabs (Zone | Line | Detector).
- 2026-11-30 Simplification Batch 2: one crossing line (two points, Both / A→B / B→A, blue with arrow and A/B), minimal tracker, own sound / confidence / 10 s cooldown, shared second look, line snapshots; Library filter by trigger.
- 2026-11-30 Simplification Batch 1: one zone (feet only), chain = score → second look (beats every other class) → cooldown; Not a person, Calibrate, masks, Advanced, presets, tracker, night profile removed; Detection page; settings schema 5 with backup.
- 2026-11-30 Simplification Batch 0: `pre-simplify` tag, settings backup, CPU/memory/test baseline; proposed items decided.
- 2026-11-30 Simplification approved: docs/SIMPLIFY.md (target scope + batches).
- 2026-11-30 v1.0.0 released on GitHub (DMG); README wording updated; Xcode 27.2 recommended settings (arm64 kept).
- 2026-11-30 Leftover cleanup: CI entitlement check fixed (3), dead code and `VideoSource` protocol removed, SecuritySpy wording in messages, RTSP tests on SecuritySpy URLs.
- 2026-11-30 Docs trimmed to current state; PHASES/QUESTIONS/FRESH_INSTALL_TEST removed, DECISIONS.md added.
- 2026-11-30 SecuritySpy is the only way to connect (URL + API key); `/102` probe removed.
