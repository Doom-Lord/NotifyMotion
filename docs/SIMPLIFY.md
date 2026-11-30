# Simplification plan — target scope (temporary)

**Status: approved by the owner 2026-11-30; Batches 0–5 done; Batch 6 next.** This file is the target. Where it differs from
PRD.md / ARCHITECTURE.md / DETECTION_AND_PIGEONS.md, this file wins; those docs keep describing the
*current code* and are updated batch by batch as things change. Delete this file in the last batch.

## New scope
Personal use only (not distributed; the GitHub repo stays **public**, so LICENSE, THIRD_PARTY_NOTICES,
SPDX headers and the About credits stay). One camera from **SecuritySpy** (owner has a 4-camera licence,
needs alerts for one) → **YOLOv9 person detection** → **1 zone + 1 line crossing** → **siren on the Tapo
hub and a sound on the Mac** → snapshot library. Goal: least code, least settings, least resources.

## Target behaviour
**Camera**: one SecuritySpy URL only (the optional detect-stream URL goes). Login sheet, Remember key in
the Keychain, reconnect back-off, camera name: unchanged.

**Detection chain** (one stream, default 5 fps, 2–15):
1. ROI crop around the zone + line (unchanged rules: +15 % margin, +35 % frame-height headroom, min 640 px) → YOLOv9 640 on the Neural Engine.
2. Person boxes ≥ **confidence** (global, default 0.50; the zone and the line may each override it).
3. **Zone**: a person whose feet point (bottom-centre of the box) is inside the polygon. No tracker needed.
4. **Line**: a person track whose feet point moves across the line segment (see below).
5. **Second look**, always on: re-run the model on a full-resolution crop of the person (box + 30 %, min 160 px); fire only if person ≥ 0.60 (setting) and person is the crop's best class. A zone that fails retries after 3 s while the person is still inside; a failed line crossing doesn't fire (the crossing moment has passed).
6. **Cooldown** per trigger: zone 30 s, re-armed after the zone has been empty 5 s or the cooldown ends; line 10 s.

Everything else in today's chain is removed (list below).

**Line crossing**
- A segment P1→P2 (normalised), drawn with two clicks on the main window; endpoints draggable. Direction: **Both / A→B / B→A**, shown as an arrow and "A"/"B" labels on the two sides.
- Minimal tracker, only for the line: greedy match by IoU ≥ 0.3 (fallback: nearest feet point within 10 % of frame width), track forgotten after 1.5 s unseen, remembers its last feet point and time.
- Crossing = the segment from the track's previous feet point to its current one intersects P1P2 (previous point ≤ 1.5 s old), side change by the sign of the cross product, direction must match the setting.
- At most one event per track per direction; jitter right on the line is covered by that + the line cooldown.

**Alarm** (per trigger: zone and line each): built-in tone, volume, output device override, **Play once / Loop until Stop** (safety stop, default 2 min), "Ring the Tapo hub" switch, Test. Global: default output, one alarm at a time. Arm/Disarm, Mute, Stop: unchanged. **Tapo hub: unchanged.**

**Snapshot library**: an event that plays a sound saves the full frame (zone or line + box + label) and the crop. Grid by day, filter by trigger and date, large view, delete, retention. **Show in Finder** stays only if it works without a file entitlement (check); no Export.

**Settings window pages**: General, Camera, **Detection** (zone + line: draw/edit, direction, confidence, cooldown; global confidence, second-look threshold, detect rate, debug overlay), **Alarm** (Mac sounds + Tapo hub), Snapshots.
Detection and Alarm each have **tabs** (segmented control at the top, owner 2026-11-30), still one draft and one Save per page:
- Detection: **Zone | Line | Detector**. Zone: draw/edit, name, on, activity, confidence, cooldown. Line: the same + direction. Detector: global confidence, second look, detect rate, debug overlay, live counts, model facts.
- Alarm: **Zone | Line | General**. Zone / Line: sound, volume, output device, Play once / Loop until Stop, "Ring the Tapo hub", Test. General: default output, loop safety stop, one alarm at a time, the Tapo hub connection and siren.
- A dot on a tab with unsaved edits; Draw Zone… / Draw Line… (and returning from the main-window editor) open the matching tab; the last tab is remembered.

**Main window, menu-bar shield, power assertion while armed, start at login, debug overlay**: unchanged. The debug overlay's reasons shrink to: low score, outside zone/line, second look failed, cooldown.

**Entitlements: 2** (app-sandbox, network.client). `files.user-selected.read-write` goes.

## Removed — confirmed by the owner
Second zone · ignore masks · size/shape filters · bird veto · median-score gate · multi-frame persistence ·
"Not a person" learned boxes and stationary suppression · dwell · "any overlap" mode · night/IR profile and
chroma meter · Sensitivity presets · Advanced page · Calibrate size · per-zone rule overrides except
confidence and cooldown · sound import · "repeat N times" · snapshot Export · detect-stream URL ·
`files.user-selected.read-write`.

## Proposed — decided by the owner 2026-11-30 (all as recommended)
- Spoken alerts: **removed** (Batch 3).
- Getting Started onboarding page: **removed** (Batch 5).
- Help → Export Diagnostics: **removed** (needs a save panel → the file entitlement; `log show` covers it) (Batch 3).
- Release tooling (`tools/release`, DMG) and the README install/Gatekeeper guide: **removed**; README becomes a short
  project page with a 2-line "build Release, copy to /Applications" note (Batch 5).
- Old-settings migration code (schemas 1–4, webcam keys, old camera Keychain item) and its fixtures: **removed**,
  replaced by the single v4 → v5 conversion (Batch 1).
- `tools/make_icon`: **removed** (the icon is committed) (Batch 5). Hikvision paths in the test server: already gone;
  its `--sub` clip goes with the detect stream (Batch 4). CI workflow: **kept**, entitlement check → 2 (Batch 3).
- FP16 model re-conversion: **skipped for now**; reconsider after Batch 4's measurements.

## Also decided (found while planning)
- A. The owner's zone "OutsideShop" loses "Any overlap" (→ feet inside) and its 5 % min height; redraw if needed.
- B. The second zone "MainGate" and its imported sound are dropped (the sound files stay on disk unused); a crossing
  there is drawn as the line after Batch 2.
- C. The SwiftData snapshot record keeps its fields (no store migration): `zoneID`/`zoneName`/`zoneColor` name the
  zone or the line; `notPerson` and `isNight` stay, always false. Existing snapshots stay.
- D. Loop until Stop keeps a fixed 1 s gap (no setting).
- E. ROI: the line's bounding box gets an extra 10 % of the frame on each side (a near-horizontal line has no height).
- F. Second look: the person must beat every other class overlapping it in the crop, not only birds.

## Settings conversion
Back up `settings.json` first (copy to `settings.pre-simplify.json` beside it). New schema 5: the first
enabled zone becomes **the** zone (its name, polygon, sound, confidence and cooldown kept; other overrides
dropped); the second zone is dropped with a log line; the line starts unset (never triggers until drawn);
filters shrink to confidence, second-look threshold and the cooldowns; removed keys are ignored by tolerant
decoding. Learned "Not a person" boxes are dropped; existing snapshots stay in the library.

## Resources
- One decode: preview, detection, ROI, second look and snapshots all use the one stream.
- Preview drawing stops while the main window is closed, minimised or fully covered (detection keeps running) — measure whether it already does.
- Owner action (no code): set the camera's stream to ~10–15 fps in the camera / SecuritySpy; decoding cost scales with frame rate and detection needs only 5.

## Batches (each: plan → small commits → build + full tests → owner checks in the app → docs updated)
0. ✅ **Baseline** (done 2026-11-30, numbers in PROGRESS.md): tag `pre-simplify`; back up settings.json; record test count, CPU (`ps -o time=` deltas over 5 min, armed, window open and closed), memory footprint.
1. ✅ **Detection core** (done 2026-11-30; 197 tests): new chain (steps 1–3, 5, 6 for the zone), remove the listed layers/presets/Advanced/night/masks/second zone, settings schema 5 conversion, tests updated (delete tests of removed layers, keep/adapt zone, ROI, second look, cooldown, postprocess).
2. ✅ **Line crossing** (done 2026-11-30; 223 tests): model + minimal tracker + engine, editor (two points, endpoint drag, direction arrow), overlay, snapshot rendering, alarm per trigger, settings. Tests: intersection geometry, direction, endpoint/touching cases, jitter, track loss, cooldown, second-look fail.
3. ✅ **Alarm + permissions** (done 2026-11-30; 221 tests; Show in Finder still to be checked by eye): remove import, repeat N, snapshot Export (and the approved proposed items), entitlements → 2; verify Show in Finder still works sandboxed. Move each trigger's sound + Tapo switch to the Alarm page (Sounds + Tapo Hub pages merge into it) and add the tabs on Detection and Alarm (see Settings window pages).
4. ✅ **Capture/resources** (done 2026-11-30; 219 tests; numbers in PROGRESS.md, measured on the test server): remove the detect-stream URL and its plumbing; pause preview drawing when hidden (it didn't before: now by `NSWindow.occlusionState`); measure vs baseline.
5. ✅ **Personal-use cleanup** (done 2026-11-30; 219 tests): Getting Started removed (first launch shows the login sheet; old `onboardingCompleted` key ignored), `tools/release` and `tools/make_icon` removed, README → short project page (stale screenshots in `docs/images/` removed). The other proposed items were done in Batches 1 and 3.
6. **Docs + final measure**: PRD, ARCHITECTURE, DETECTION_AND_PIGEONS, DECISIONS, PERMISSIONS (2 entitlements), CLAUDE.md, README; CPU/memory vs baseline into PROGRESS.md; delete this file.
