# PROGRESS

> Short and current. Update at the end of a session only where something changed.
> Full history (phases 0–6, v1.1 redesign, webcam/SecuritySpy changes): `git log` and
> `git show e36cefe:PROGRESS.md` (the last full version).

## Status
- Working app on `main`, in daily use on the owner's Mac (SecuritySpy, 1 zone + 1 line, 5 detect fps, armed).
- **Simplification done** (2026-11-30, Batches 0–6; plan: `git show 790ade7:docs/SIMPLIFY.md`, old code: tag `pre-simplify`): personal use, one stream, 1 zone + 1 line, short chain, Mac tone, 2 entitlements. Tapo hub siren removed afterwards (same day). Numbers below.
- Mode: **polish and refactor**, personal use. v1.3.0 (build 13) released on GitHub 2026-12-03 at the owner's request (v1.2.0 build 12 on 2026-12-01, v1.1.0 build 11 and v1.0.0 build 9 on 2026-11-30); releases only when the owner asks, otherwise build Release and copy to /Applications.
- Tests: 230 in 51 suites (the RTSP integration suite skips without its test server). CI: `.github/workflows/ci.yml` (macos-latest, no Neural Engine → CPU limits in `SteadyStateTests`).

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
- Remaining review cleanup: Regions crop dedup.
- 24 h soak on the current build.

## Recent changes (last 10, newest first)
- 2026-12-05 Release builds are universal, Apple silicon + Intel (owner): `ARCHS` override dropped, README build command uses `-destination 'generic/platform=macOS'`; the `Float16` test is arm64-only. Not yet run on an Intel Mac.
- 2026-12-03 v1.3.0 (build 13) released on GitHub with a DMG (owner asked): Play twice; installed in /Applications.
- 2026-12-03 Alarm "Play" has a third choice, **Play twice** (owner): the sound plays two times with the fixed 1 s gap; saved as `"mode": "twice"` (schema unchanged; an older build reading it falls back to Play once).
- 2026-12-01 Tests for the Settings session (`SliceEditor` save/revert/refresh, unsaved pages, Detection/Camera Save through real controllers), `DetectionPage.mergedLine` (replaced / missing line) and `SoundController` arm + trigger decisions; `SoundController(sendPlay:)` lets tests record play requests instead of sounding (no behaviour change).
- 2026-12-01 Post-audit follow-up (no behaviour change): second-look ⓘ and `SecondLook` comments say the person must beat an overlapping animal (carried/ridden objects don't count); `settingsPane` comment points to `goToSettings(_:)`; `zoneFallback` private; `FileImage` drops a load whose task was cancelled.
- 2026-12-01 v1.2.0 (build 12) released on GitHub with a DMG (owner asked): the external review's fixes and cleanups; installed in /Applications.
- 2026-12-01 Owner's calls on the review: the Library info no longer shows "· night" on old snapshots (the SwiftData column stays); Debug: a dropped clip that can't be played shows "Can't play this clip" with Back to Camera instead of spinning on "retrying in 0 s".
- 2026-12-01 External review, Batch C (duplication): a NaN/∞ loop limit falls back to 120 s (was NaN / a range end); one `Color(ZoneColor)`, `percentText`, `Geometry.nearestIndex`, CoreAudio `uint32` helper; Library filters once per render; About reads each text file once, when opened; settings schema header read once; `Zone.defaultCooldown`; shared test helpers. Replay unchanged.
- 2026-12-01 External review, Batch B (dead code): one-time Keychain migration removed after checking the owner's settings.json (no Keychain/Security code left; an old `rememberLogin` just shows the login sheet); RTSPURL keeps only the SecuritySpy `auth=` key (`RTSPKey`, one parse; `user:pass@` still stripped and redacted); no stream role / hub name (log prefix `rtsp:`); ZoneEditorModel simplified (+ first tests); unused methods/parameters gone; `Duration.seconds` in Support. Replay unchanged.
- 2026-12-01 External review, Batch A (user-visible): second-look crops keep person + COCO animals (a dog can veto, a bicycle/backpack can't; replay unchanged); Settings context menu asks about unsaved edits; Alarm warnings / loop note follow the draft; stale copy (Detector tab, "zone and line", About licences); menu-bar label says muted; removed-output log names the device; FrameHub stats republish only on visible change.
