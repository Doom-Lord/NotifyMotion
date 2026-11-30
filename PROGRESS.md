# PROGRESS

> Short and current. Update at the end of a session only where something changed.
> Full history (phases 0–6, v1.1 redesign, webcam/SecuritySpy changes): `git log` and
> `git show e36cefe:PROGRESS.md` (the last full version).

## Status
- Working app on `main`, in daily use on the owner's Mac (SecuritySpy, 2 zones, 5 detect fps, armed).
- Mode: **polish and refactor**. No GitHub release yet — the owner asks for one when ready (`tools/release/README.md`).
- Tests: ~228 (RTSP + Tapo integration suites skip without their test servers). CI: `.github/workflows/ci.yml` (macos-latest, no Neural Engine → CPU limits in `SteadyStateTests`).

## Known issues
- **CoreAudio listener leak**: `leaks` grows ~150 small blocks (≈ 10 KB) per 45 min, CoreAudio `ListenerBinding`s from AVAudioEngine start/stop (engines stop after 30 s idle). Harmless in size; could keep/reuse the engine.
- **Frame pipeline not allocation-free**: vImage scalers allocate 4 transient shear buffers per frame; footprint is flat. `SteadyStateTests` guards it with a small margin (process-wide counter, can flake under load).
- **Sheet animations pause main-queue work ~250 ms** (Library large view, login sheet): a trigger then sounds up to 0.25 s later.
- **One ROI for both zones**: zones far apart → their union ≈ whole frame → no crop, less detail for far people (per-zone crops in Backlog).
- **People behind the gate bars** score 0.3–0.7 frame to frame; may need the zone's confidence override.
- **No real IR sample yet** in `samples/night/`; night detection is tuned on a grayscale copy.
- **Core ML converts BGRA → planar float on the CPU** (~2 ms CPU per inference, the largest detection cost). Fix = re-converted model with FP16 multi-array input (Backlog).
- Snapshot ≈ 0.8–0.9 MB at 1080p (2,000 ≈ 1.7 GB).
- No real USB/Bluetooth/AirPlay speaker tested (device loss tested with `tools/fake_speaker`).
- Detection preset vs Advanced: both edit the filters; with unsaved edits on both pages the last Save wins for overlapping knobs.
- Not yet checked by eye after the Settings redesign: dark mode, VoiceOver.
- A system framework makes a silent Accessibility TCC preflight at launch (no prompt; not our code).
- A leftover test server can hold port 8554: start another with `--port 8574 --control-port 8575`.
- README links `NotifyMotion-1.0.0.dmg` on the latest release, which doesn't exist until the first release.
- `tools/release/make_release.sh` prints "5 entitlements" in its success line although it checks the 3.
- Code comments still cite `QUESTIONS.md` / `PROGRESS.md` decisions (e.g. `SoundSettings`, `LibrarySettings`, `TapoSettings`); point them at docs/DECISIONS.md during refactors.

## Backlog (only when the owner asks)
Product:
- GitHub release (DMG, fresh-account test) — when the owner asks.
- Arm schedule (e.g. 22:00–07:00) / away mode.
- Opt-in macOS notification with a snapshot thumbnail (asks for permission only when enabled).
- Zone dwell / loitering and direction-of-travel triggers.
- Stats view: triggers per day, per-reason reject counts.
- Optional webhook / MQTT to Home Assistant (no new permission).
- Tapo: H100 hub (KLAP over HTTP); ring only at night; per-zone siren sound; ring a Tapo camera's siren.
- Library: search by time of day, "Not a person" filter, per-zone retention; large view as its own window; 2–3 frame sequence per event.
- Replay the Sensitivity presets on more owner clips (moments SecuritySpy fired and NotifyMotion didn't).
- Calibrate size from a saved snapshot; per-zone ROI crops; smooth box tracking between detections; bird trails in debug.
- Keep an engine running while armed for Bluetooth speakers that clip the first half-second (measure first).
- Per-zone Test from the Alarm menu; volume preview while dragging.
- Developer ID signing + notarisation if a paid account appears; release CI job on a tag; Sparkle (opt-in); localisation.
Engineering:
- Re-convert the model with an FP16 multi-array input (skip Core ML's CPU BGRA→float).
- Remaining review cleanup: remove `Frame.pts`; Regions crop/RMS dedup; CoreAudio `scalar<T>` helper (+ fake_speaker `/ 4`); `PolygonEditor.hitVertex` reuse; UI dedup (Night/IR steppers, `ZoneColor`→`Color`, rounding helpers, About `DisclosureGroup`); `TapoController.closeClient()` reuse; test-helper consolidation (iou, bundle tokens, tempDir, polling loops).
- 24 h soak on the current build with the hub set up.

## Recent changes (last 10, newest first)
- 2026-11-30 Docs trimmed to current state; PHASES/QUESTIONS/FRESH_INSTALL_TEST removed, DECISIONS.md added.
- 2026-11-30 SecuritySpy is the only way to connect (URL + API key); `/102` probe removed.
- 2026-11-30 Webcam support removed (3 entitlements left).
- 2026-11-30 Settings in SecuritySpy's layout: sidebar, card pages, a draft per page with Save / Revert.
- 2026-11-29 Zones / Ignore Masks pages without their own picture; shapes drawn on the main window.
- 2026-11-29 External code review: bug fixes, migration moved into `SettingsStore.migrate`, replay decoupled, dead code removed.
- 2026-11-29 Camera name; Snapshot Library button in the title bar; zones as tabs.
- 2026-11-29 Debug test URL no longer overwrites the real camera; settings saves serialised.
- 2026-11-29 UI redesign: preview-only main window, Settings window; Sensitivity presets (Balanced default).
- 2026-11-29 Tapo H200 siren; opt-in Keychain for the camera key.
