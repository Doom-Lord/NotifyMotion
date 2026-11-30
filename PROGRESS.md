# PROGRESS

> Short and current. Update at the end of a session only where something changed.
> Full history (phases 0–6, v1.1 redesign, webcam/SecuritySpy changes): `git log` and
> `git show e36cefe:PROGRESS.md` (the last full version).

## Status
- Working app on `main`, in daily use on the owner's Mac (SecuritySpy, 1 zone + 1 line, 5 detect fps, armed).
- **Simplification done** (2026-11-30, Batches 0–6; plan: `git show 790ade7:docs/SIMPLIFY.md`, old code: tag `pre-simplify`): personal use, one stream, 1 zone + 1 line, short chain, Mac tone, 2 entitlements. Tapo hub siren removed afterwards (same day). Numbers below.
- Mode: **polish and refactor**, personal use. v1.0.0 (build 9) was released on GitHub 2026-11-30; no more releases or DMGs (release tooling removed): build Release, copy to /Applications.
- Tests: 205 in 44 suites (the RTSP integration suite skips without its test server). CI: `.github/workflows/ci.yml` (macos-latest, no Neural Engine → CPU limits in `SteadyStateTests`).

## Simplification: baseline vs final (owner's Debug build from Xcode, live camera, armed, 5 fps, debug overlay on)
| | Batch 0 (87b9be8) | Batch 6 (790ade7 + docs) |
|---|---|---|
| Tests | 228 in 45 suites | 219 in 46 suites |
| CPU, window open (300 s) | 11.7 % (10.5–13.7 / min) | **10.7 %** (10.3–11.0 / min) |
| CPU, window closed (300 s) | 9.2 % (8.9–9.7) | **9.3 %** (8.9–9.4) |
| Footprint | 109 → 140 (5 min open) → 129 MB (5 min closed) | 131 (~30 min up) → 132 → 134 MB |

- Both within this Mac's ±2-point noise (it runs other camera software): the simplification made the app smaller,
  not measurably cheaper. Closing the window apparently already stopped most preview work before (closed was 2.5 points
  below open at the baseline too); the new occlusion pause also covers minimised / fully covered. The CPU is decode (camera 15 fps) + Core ML's CPU BGRA→float
  conversion (Backlog: FP16 re-conversion, now the obvious next step if CPU matters).
- Final run measured read-only on the owner's running instance (pid 24622, `ps` / `footprint`), camera URL at 15 fps.

### Batch 0 details (2026-11-30, tag `pre-simplify` = 87b9be8)
- Tests: 228 in 45 suites, all pass with the RTSP + Tapo test servers up (15 skip without them).
- CPU, owner's **Debug build launched from Xcode** (under the debugger), armed, live SecuritySpy camera, 5 detect fps,
  debug overlay on, `ps -o time=` deltas over 300 s: **11.7 %** with the main window open (10.5–13.7 per minute),
  **9.2 %** with it closed (8.9–9.7). Compare later runs on the same kind of build.
- Memory (`footprint`): 109 MB one minute after launch → 140 MB after 5 min open → 129 MB after 5 min closed.
- Settings backup: `settings.pre-simplify.json` next to `settings.json` in the container.

### Batch 4 test-server measurement (2026-11-30, a1a324f) — not the same setup as the baseline
- Debug build from `build/` launched **from the shell** (no debugger), **local RTSP test server**, a plain 1920×1080
  **25 fps** H.264 clip (no people: no second looks, no triggers), armed, 5 detect fps, debug overlay on, the only
  NotifyMotion running; `ps -o time=` deltas over 300 s.
- CPU: **10.1 %** window open and in front (10.0–10.2 per minute), **8.2 %** window closed (8.2 every minute).
  Detection stayed at 5.0/5 fps while closed; the log shows the preview pausing/resuming on hide/show.
- Memory (`footprint`): 70 MB ~30 s after launch → 75 MB after 5 min open → 76 MB after 5 min closed
  (baseline 109 → 140 → 129 MB; the 0.4 s frame ring is gone).
- Not comparable 1:1 with the baseline (no debugger, 25 fps clip, nobody in the picture); see the table above.

## Known issues
- **Dropped clip not yet tried by eye**: the sandbox read on a drop from Finder is untested in the app (unit tests cover playback); if it fails, the log says `can't play the clip`.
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
- Arm schedule (e.g. 22:00–07:00) / away mode.
- Opt-in macOS notification with a snapshot thumbnail (asks for permission only when enabled).
- Zone dwell / loitering and direction-of-travel triggers.
- Stats view: triggers per day, per-reason reject counts.
- Optional webhook / MQTT to Home Assistant (no new permission).
- Library: search by time of day; large view as its own window; 2–3 frame sequence per event.
- Replay more owner clips (moments SecuritySpy fired and NotifyMotion didn't).
- Smooth box tracking between detections; bird trails in debug.
- Keep an engine running while armed for Bluetooth speakers that clip the first half-second (measure first).
- Per-zone Test from the Alarm menu; volume preview while dragging.
Engineering:
- Re-convert the model with an FP16 multi-array input (skip Core ML's CPU BGRA→float).
- Remaining review cleanup: Regions crop dedup; CoreAudio `scalar<T>` helper (+ fake_speaker `/ 4`); `PolygonEditor.hitVertex` reuse; UI dedup (`ZoneColor`→`Color`, rounding helpers, About `DisclosureGroup`); test-helper consolidation (iou, bundle tokens, tempDir, polling loops).
- 24 h soak on the current build.

## Recent changes (last 10, newest first)
- 2026-11-30 Debug builds: drop a video clip on the main window to play it through the whole chain instead of the camera (`ClipSource`, loops with a 2 s gap; right-click → Back to Camera). No new entitlement.
- 2026-11-30 Line not firing on the gate clips: the line sat on the gate threshold, where feet are never seen on the far side (gate leaf / bars hide them); replay shows a line ~1 m inside fires on entry and exit. Replay `--verbose` prints feet point + side; placement note in DETECTION_AND_PIGEONS.md.
- 2026-11-30 Keychain dropped: the SecuritySpy URL is saved whole in settings.json (`auth=<resource token>`, never logged); launch connects without the sheet; one URL field in the login sheet and Settings → Camera; a remembered key is moved out of the Keychain once.
- 2026-11-30 Tapo hub siren removed (H200 changed DHCP address, no reservation possible on the Jio router): speakers only; `tapo` settings dropped on load, its Keychain item deleted at launch, python-kasa credit and the fake hub tool removed.
- 2026-11-30 Simplification Batch 6: docs brought up to the final state (CLAUDE.md, DECISIONS, DETECTION), SIMPLIFY.md deleted, final CPU/memory vs baseline.
- 2026-11-30 Simplification Batch 5: Getting Started guide removed (first launch shows the login sheet), `tools/release` + `tools/make_icon` removed, README is a short project page (old screenshots removed).
- 2026-11-30 Simplification Batch 4: one stream (detect-stream URL, probe and frame ring removed; replay detects on full frames; test server without `--sub`); preview and boxes pause while the main window is hidden; CPU/memory measured on the test server.
- 2026-11-30 Simplification Batch 3: built-in tones only, Play once / Loop until Stop (1 s gap); no import, spoken alerts, Export or Export Diagnostics; 2 entitlements; Alarm page (Zone | Line | General) replaces Sounds + Tapo Hub; Detection tabs (Zone | Line | Detector).
- 2026-11-30 Simplification Batch 2: one crossing line (two points, Both / A→B / B→A, blue with arrow and A/B), minimal tracker, own sound / confidence / 10 s cooldown, shared second look, line snapshots; Library filter by trigger.
- 2026-11-30 Simplification Batch 1: one zone (feet only), chain = score → second look (beats every other class) → cooldown; Not a person, Calibrate, masks, Advanced, presets, tracker, night profile removed; Detection page; settings schema 5 with backup.
