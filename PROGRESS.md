# PROGRESS

> Claude updates this file at the end of every session. Newest entry on top.

## Current status
- Phase: **6 — Hardening & v1.0 release: code done, release pending** (2026-11-29). Left: rebuild the DMG from `main` (it now includes the Tapo hub and the Keychain login), the owner's fresh-account test (docs/FRESH_INSTALL_TEST.md), then GitHub Release v1.0.0. Next after that: **Phase 7**.
- Since v1.0 code: **Sensitivity presets** (Balanced default: first frame in a zone + second look, no 70 % median gate). Built; **tests not run yet** (run them before the next push), not yet checked by eye in the app.
- GitHub repo: https://github.com/Doom-Lord/NotifyMotion (public, GPL-3.0-or-later)
- Last working build: `main` (196 tests locally, Release build OK: `adhoc,runtime`, exactly the five entitlements, no debug hooks, only system dylibs). Phase 5: 162 tests. Phase 4: 146 tests. Phase 3: 117 tests. Phase 2: 70 tests; RTSP integration + C922 hardware tests skip in CI). Phase 1: CI green. Phase 0: Xcode 27.2 / macOS 27.2 (Mac mini M4), CI on `macos-latest` (Xcode 26.6 / macOS 26.7, no ANE on the runner so it logs devices=GPU,CPU)

## Phase log

### Simpler detection: Sensitivity presets (2026-11-29, owner request)
- Owner: the chain had too many layers, YOLOv9 should beat SecuritySpy on its own, and pigeons don't justify the wait. Replay on the owner's clips agreed: no pigeon scored above 0.47 as a person (L3 alone stops them, "two layers to spare"), while the stricter layers cost real people (man behind the gate never fired with both zones) and time.
- `FilterSettings.Sensitivity` High / Balanced / Strict (`applying(_:)`, `sensitivity` = matching preset or nil = Custom). New defaults = **Balanced**: threshold 0.50 (= minScore, no separate median gate), **persistence 1** (the second look on the full-resolution crop is the confirmation, so a person fires on their first frame in the zone + ~10 ms), min aspect 0.5, no extra night frame. Strict = the v1.0 defaults exactly. No engine change.
- Schema 3: a v1.0 file whose preset knobs match the old defaults moves to Balanced; a hand-tuned (Custom) one is left alone; other filter fields (cooldown, ROI…) are kept either way. Zone overrides are kept (e.g. a zone confidence override still applies).
- Settings → Advanced: segmented Sensitivity picker + one-line summary; the per-layer sections are behind **Show all settings**. Persistence help texts no longer assume 3 frames. README, DETECTION_AND_PIGEONS.md (preset table), PHASES.md updated.
- Tests: frame-counting tests use `FilterSettings.strict` (their old defaults); new migration + preset tests. **Not run** (owner asked not to run tests this session); app build only. `tools/replay` target fixed (it no longer compiled since AppSettings needs `RetentionPolicy` / `TapoProtocol` / `TapoHubClient`).
- Launched the Debug build against the real camera (2 zones, 5 fps, armed): starts cleanly. On disk settings.json is still schema 2 / Strict values until the next save; the Balanced switch in the Advanced picker is not yet checked by eye. The owner's zones keep their own confidence overrides (45 % and 55 %), which win over the preset.
- Not done: replay comparison of the presets on `samples/` (stopped by the owner), live check in the app, detect fps stays 5 (10 fps would save at most one 0.2 s frame now that Balanced fires on the first frame).

### Phase 6 — Hardening & v1.0 release (2026-11-29, release pending)
Done:
- **Keep running**: closing the window keeps the app (and detection) running; a permanent **menu-bar shield** (slash = disarmed, filled = armed, bell while a sound plays, muted symbol) with status, camera line, Stop, Arm/Disarm ⌘⇧A, Mute, Open NotifyMotion, Snapshot Library, Settings, Quit. Dock icon reopens the window.
- **Power**: `PreventUserIdleSystemSleep` IOKit assertion while armed ("NotifyMotion is armed and watching the camera"), released on disarm/quit (checked with `pmset -g assertions`). The display can still sleep.
- **Start at login** (Q5): Settings → **General** (new first tab), `SMAppService.mainApp`, off by default, with an "approve in Login Items" hint. Not clicked by Claude.
- **Steady state** (`Tests/SteadyStateTests.swift`): a libmalloc `malloc_logger` counter runs 2 × 200 people_pigeons frames through `FrameProcessor`. Debug went from ≈ 15,000 to ≈ 1,265 allocations per frame (generic `sort`/`contains(where:)` coroutine frames at -Onone; now `vDSP_vsorti` + stable fix-up and pointer loops in decode/NMS). **Not literally zero**: vImage's scalers allocate 4 internal shear buffers (~1–1.5 MB) per frame even with a temp buffer (`kvImageDoNotTile` didn't help); they are freed at once and the footprint is flat (150 → 150 MB). The test guards: ≤ 4 large allocations/frame, no growth between batches, footprint < 20 MB growth.
- **Soak** (shorter run, owner's choice instead of 24 h):
  - Test server, 20 min: CPU ≈ 13 %, footprint 102 → 125 → 107 MB, threads 22–25, FDs 64–65.
  - **Live camera, 43 min** (16:20–17:03; ended when another Claude session's test run sent SIGTERM): 14 triggers, sound 8–75 ms after the trigger, snapshots saved in 28–67 ms, detection 5 fps on the sub-stream at 8–12 ms, CPU ≈ 12 %, threads 24 throughout, FDs 77 → 85, footprint 155–206 MB (the jump at 16:50 came with an open panel for a sound import), 0 unredacted credentials in the log. Camera changed during the run (owner): main stream 25 → 15 fps, sub-stream 10 fps / I-frame 30 (decoder rebuilt, no reconnect).
  - `leaks`: 1 leak (80 B, an AUVoiceIO CFString) at 10 min, 148 (9.5 KB) at 43 min, almost all CoreAudio `ListenerBinding`s from engine start/stop (see Known issues).
- **Settings schema 2**: `onboardingCompleted`; old files migrate to "guide done"; an unreadable file is kept as `settings.unreadable.json`, a newer-version file as `settings.v<N>.json` before defaults are used. `Tests/SettingsMigrationTests.swift` with one real settings file per phase (1–5).
- **Getting started guide** (3 steps, in the side panel, not modal): camera → draw a zone → pick a sound + Test + Arm; ticks itself off, Skip / Done, Settings → General brings it back. A first run doesn't open the login sheet by itself. Checked on a fresh container (separate-bundle-id build): reached step 3, ⌘⇧A armed, Return = Done.
- **App icon** (`tools/make_icon`, Core Graphics, CC0), About with source link and the full notices, version **1.0.0**.
- **Help menu**: README link, **Export Diagnostics…** (version, macOS, settings, this run's log; credentials redacted twice; tested).
- **README** rewritten (features, install incl. Gatekeeper "Open Anyway", setup guide, everyday use, privacy, where data lives, uninstall, build), screenshots from the CC0 fixture stream (never the owner's camera).
- **Release**: `tools/release/make_release.sh` → Release build, checks (codesign strict, `runtime` flag, exactly 5 entitlements, no debug env hooks, `otool -L` system only), `dist/NotifyMotion-<ver>.dmg` (app, Applications link, LICENSE, notices, READ ME FIRST) + `SHA256SUMS.txt`. Ad-hoc signed (Q12); a quarantined DMG is rejected by `spctl` as expected → README's Open Anyway step.
- Docs: QUESTIONS Q5/Q12, PERMISSIONS (expected prompts on a fresh account, SMAppService, power assertion), ARCHITECTURE (app lifecycle, schema 2), `docs/FRESH_INSTALL_TEST.md`.

Acceptance:
- [ ] **Fresh user account, end to end, only the expected prompts** — owner runs docs/FRESH_INSTALL_TEST.md with the DMG rebuilt from `main`; Claude then checks the TCC/app logs.
- [ ] GitHub Release v1.0.0 (DMG + SHA256SUMS + notices) — after the test.

### Remember the camera login (2026-11-29, owner request)
- Login sheet: **Remember the login in the Keychain** (off by default). On: username + password as one Keychain item (`com.doomlord.NotifyMotion.camera` / `login`, JSON), `rtsp.rememberLogin` in settings.json; the next launch reads it off the main actor and connects without the sheet (a rejected login still shows the sheet, prefilled with Remember on). Off, or a login without it, deletes the item. Settings → Camera → **Forget Saved Login**. General → Startup text says which applies.
- The app as **unit-test host** no longer uses the remembered camera login or starts the Tapo hub (`Bundle.isUnitTestHost`): with the owner's login remembered (ticked on a login sheet the test host showed, 17:18), the test host connected to the real camera and hub during tests, which broke the steady-state allocation test and the diagnostics test. Login tests stop their sources instead of switching to the (real) webcam. Diagnostics test uses a username nobody else logs in with.
- Tests: 196 (+4: item round trip incl. quotes/colons, remember → saved → read back → forget, login without Remember deletes, old settings default off). 4 full runs in a row green.
- Not clicked by Claude (no computer use in this session): the Remember checkbox and Forget Saved Login.

### Tapo hub siren (H200), native (2026-11-29, owner request)
The Zorin version (NotifyMotionforZorin) rings a Tapo hub through python-kasa; this is the same feature in Swift, no Python.
Done:
- **Protocol** (`Sources/Audio/TapoProtocol.swift`, pure): port of python-kasa's SSL-AES transport: handshake 1 (cnonce → nonce + `device_confirm`, password hash SHA-256 or MD5 picked by matching the confirm), handshake 2 (`digest_passwd` → `stok`, `start_seq`), AES-128-CBC/PKCS#7 via CommonCrypto with `lsk`/`ivb` keys, `Tapo_tag` + `Seq` headers, `multipleRequest` with `getDeviceInfo`, `getSirenTypeList`, `getSirenConfig`, `getSirenStatus`, `setSirenConfig` (duration, volume "1"–"10", siren_type), `setSirenStatus` on/off. Small Sendable `JSONValue` with deterministic encoding (the tag hashes the exact body).
- **Client** (`TapoHubClient`, actor): URLSession (ephemeral, 10 s), the hub's self-signed certificate accepted for its own address only, the account email first and then `admin` as username (like python-kasa), one re-login + retry on session errors (HTTP 401/500, -40401, -40413…), `setSirenConfig` skipped when unchanged this session. The unencrypted MD5 "less secure" login is **not** implemented (a fake hub could use it to get an unsalted MD5 of the password).
- **App**: `TapoController` (main actor; commands serialised, off the main thread): connect/check, ring on trigger, stop, test, forget, relaunch reads the Keychain off the main actor. `SoundController.trigger` rings the hub when the zone's sound plays (armed, not muted, policy says play) and `ZoneSound.ringsHub` (default on); `stopAll` (Stop, ⌘., Disarm, Mute) stops it; the Stop button / menu-bar bell also show while the hub rings. **Settings → Tapo Hub** tab (IP, email, password, Remember, Connect, status with model/name, siren sound from the hub's list, volume 1–10, duration 5–300 s, Test Hub Alarm 5 s, Forget Hub) and a per-zone "Ring the Tapo hub" switch.
- **Settings**: `AppSettings.tapo` (enabled, host[:port], email, rememberPassword, sound, volume, durationSeconds) — tolerant decoding, no schema bump; no password field.
- **tools/tapo_test_hub/server.py**: fake H200 (stdlib + `openssl enc`): real handshake, tag/seq checks, encrypted multipleRequest, siren state with auto-off, single session (a new login replaces the old one, like a real hub kicking the app), `--md5`.
- Tests: 192 (+20 with the fake hub up; the 7 integration tests skip without it): vectors computed independently in Python/openssl for hashes, digest, `lsk`/`ivb`, tag and AES; request encoding; clamping; response parsing; address parsing; settings defaults/sanitising/no password key; client ring/stop/wrong password/re-login/unknown sound/unreachable; `TapoController` connect → ring → stop → relaunch from the stored password → Remember off → Forget. All passed against the SHA-256 and the `--md5` fake hub.
- Checked: Keychain save/update/read/delete from the sandboxed ad-hoc app (one-off test, removed): no prompt.

- **Real H200 (owner, Debug app, 2026-11-29)**: Connect from Settings → Tapo Hub logged in as `admin` (the email isn't accepted as username), `H200, 19 siren sounds`; zone triggers rang it (`ring the Tapo hub (OutsideShop) for 10 s, volume 3`), Stop stopped it; no hub errors in the log. URLSession's default TLS works with the hub. The owner then turned "Ring the Tapo hub" off for both zones.
- The soak run (pre-Tapo build) was stopped at the owner's request; the 24 h soak is to run on the final build with the hub set up. Build number 7 for the DMG with the hub.


### Phase 5 — Snapshot library (2026-11-29)
Done:
- **Frames**: the main-stream `FrameHub` keeps ~0.4 s of frames (`FrameRing`, ≤ 12, off for other hubs); `DetectionPipeline` attaches the main-stream frame nearest in time to the detect frame whenever it has trigger events.
- **Only when a sound plays**: `onTrigger` now returns the `AlarmPolicy.Decision`; `DetectionController.handle` saves a snapshot only for `.play` (disarmed / muted / already playing / other zone → none, the trigger is still counted).
- **Library core** (`Sources/Library/`): `SnapshotRenderer` (VideoToolbox → CGImage, zone polygon + green box + `person 87% · Zone · 14:03:22` label, clean crop box + 25 % ≥ 96 px, JPEG 0.8, no EXIF/GPS), `SnapshotStore` (actor with its own SwiftData context: `Snapshots/<yyyy-MM-dd>/<uuid>.jpg` + `_crop.jpg` + `index.store`; add / all / delete / setNotPerson / prune / reconcile orphans both ways at launch), `RetentionPolicy` + `LibrarySettings` (30 days / 2,000 by default, Q8; each limit can be turned off, never both).
- **LibraryController** (main actor): renders on a utility task, list newest first, retention at launch + hourly + after a save over the count, delete, Export… (folder panel, readable names `2026-11-29 15.32.40 OutsideShop.jpg` + ` crop.jpg`), Show in Finder, drag a thumbnail to Finder, "Not a person" → `AppSettings.falsePositives` (now with snapshot id, zone, snapshot date) → engine config, Undo, remove one, Clear All.
- **UI**: Library window (Window menu → Snapshot Library ⌘L, side panel "Snapshots" with the last one + Open Library): grid with pinned day headers (Today / Yesterday / date), zone + date filters (All, Today, 7 days, 30 days, On day…), inspector (crop, time, zone, median + second-look score, box in px, sound, frame size, Not a Person, Open / Export / Show in Finder / Delete), large view sheet (annotated frame + crop + details, ←/→, ⇧⌘N, Delete…, Esc), keyboard (arrows, ⇧-arrows, ⌘A, Return/Space, Delete or ⌘⌫ → confirmation, ⌘E Export), context menu. **Settings → Library**: retention steppers + size, learned "Not a person" boxes (crop thumbnail, zone, when, size, Remove, Clear All). Advanced's Clear also unmarks the snapshots.
- **Entitlement**: `files.user-selected.read-write` replaces `read-only` (asked the owner: Export… needs to write; read-write includes the sound import's read). Still exactly five; CI check updated.
- Debug only: ⌥⌘⇧E simulates 100 snapshot events (current frame, random boxes, spread over 40 days); `NOTIFYMOTION_DEBUG_HANGS=1` logs main-thread stalls > 100 ms.
- Tests: 162 (+16): frame ring/hub nearest, retention (age, count, both, none), library settings (defaults, clamping, Phase 4 file, round trip), renderer (crop rect, pixels of box/zone, JPEG without GPS, NV12 camera frame), store (order, files, delete + empty day folder, reopen, notPerson, prune 40 → 30 → 25 files included, reconcile both ways, 100 × 1080p timings), wiring (snapshot only on `.play`, delete), and end to end with the real model for "Not a person".

Acceptance check:
- [x] **100 simulated events → library smooth**: live (Debug app on the test server, Library open): ⌥⌘⇧E saved 100 1080p snapshots in 2.2 s on a background task with **0 main-thread stalls** (monitor on); 105 arrow-key steps scrolling through 84 snapshots grouped over 30 days: **0 stalls > 100 ms**, thumbnails filled in as rows appeared (window captures). Library of 117 loads in 48 ms at launch. Unit test, 100 × 1080p: index load 2 ms, thumbnail 4.2 ms each (off the main actor), cached lookups 0.1 ms total, save 10 ms each. The only "stalls" (~250 ms) are opening/closing the large-view sheet: `sample` shows AppKit's sheet animation running a nested run loop that waits (`NSMoveHelper _doAnimation` → `mach_msg`), ≈ 20 ms of real work per toggle.
- [x] **Retention prunes correctly**: live, the simulated events spread over 40 days → `retention (30 days / 2000 snapshots): deleted 25 snapshots, 81 left` (the ones older than 30 days, files and index); unit tests prune by age (40 → 30), then by count (30 → 25) with exactly 50 JPEGs left, a second run deletes nothing; reconcile removes unindexed files, entries without images and empty day folders.
- [x] **"Not a person" suppresses a repeated stationary FP**: end to end with the real model (`notAPersonSuppressesARepeatedStationaryFalsePositive`): the people photo stands in for a statue in a zone (cooldown 5 s), 20 s → **4 triggers** with 4 snapshots; Not a Person on the distinct boxes (as the owner would, including the next still box that then fired) → **0 triggers** in the next 20 s, none of the marked boxes ever fires again; Undo and Clear All take the boxes out and unmark the snapshots. Live on the test recording: ⇧⌘N on the OutsideShop doorway snapshot → `config: 2 zones, 0 masks, 1 learned FPs` → 2–4 `learnedFalsePositive` rejections a minute and the doorway trigger at each loop start (median 0.71) is gone; the same woman still fires 1.3 s later once she walks into the zone (box IoU 0.49 with the learned one), i.e. people walking through still count.
- Also: live trigger → snapshot **9–28 ms after the trigger**, rendered + written in 40–49 ms, 780–940 KB per event (1080p frame ~750–900 KB + crop ~40 KB), sound start unchanged (8–55 ms after the request); Export… wrote both files into a folder picked in the panel (sandbox OK); multi-select + Delete key showed the confirmation (the final Delete click was not done by Claude: macOS gives a destructive button no Return default; `LibraryController.delete` is unit-tested). App CPU (Debug, 5 detect fps, armed, snapshots now and then, `ps` over 90 s): **16.4–18.0 %**; the Phase 4 build measured right after under the same conditions: 15.8 % (with the frame history off: 16.4 %), i.e. within the ±2 noise. 0 unredacted credentials in the last hour of logs (96 `testuser:***@`). Release build: exactly the five entitlements, `runtime` flag, the Debug-only simulate/env strings absent.
- The owner's Xcode run of the app was quit for the live tests (with permission); settings.json backed up before and restored after. Afterwards the 144 test snapshots (128 MB, all written during the live tests) were deleted at the owner's request by removing the `Snapshots/` folder while the app was quit; the library starts empty.

### Phase 4 — Sounds & output devices (2026-11-29)
Done:
- **Audio core** (`Sources/Audio/`): `AudioDeviceList` (CoreAudio output devices by stable UID, built-in first; hidden devices and CoreAudio's private `CADefaultDeviceAggregate-*` skipped) + `AudioDeviceWatcher` (device add/remove + default-output change). `OutputRouting` (zone override → global → system default; a missing chosen device falls back to the system default with a warning and is used again when it returns). `SoundPlayer` (own serial queue; one `AVAudioEngine` per device with `kAudioOutputUnitProperty_CurrentDevice` set; one player node per zone so zones mix with their own volume; buffers preloaded; once / repeat N with gap / loop with gap + hard safety stop; device loss or engine configuration change → active playbacks restart on the right device; engines stop after 30 s idle; `inputNode` never touched). `PlaybackSchedule`, `Snooze`, `AlarmPolicy` (armed, muted, same zone never stacks, other zone mixes unless "one alarm at a time").
- **Sounds**: the 7 tones from `tools/make_sounds` (CC0, 48 kHz CAF, deterministic) + 3 spoken alerts ("Person detected", "Zone one", "Zone two") rendered with `AVSpeechSynthesizer.write` on the user's Mac at first use and cached in `Sounds/Spoken/` + imports (WAV/AIFF/MP3/M4A/CAF via the open panel, checked with `AVAudioFile`, ≤ 30 s / 50 MB, copied into `Application Support/NotifyMotion/Sounds/`, rename/delete in Settings → Sounds; zones using a deleted import go back to the default).
- **Settings**: `Zone.sound` (`ZoneSound`: sound id, volume, mode, repeat count 2–10, gap 0–5 s, own output device + last name) and `AppSettings.sound` (`SoundSettings`: armed, global output + name, one alarm at a time, loop safety stop 10 s–30 min default 2 min, imports), tolerant per-field decoding + clamping; Phase 3 files load unchanged. New zones get a sound no other zone uses (doorbell, then triple beep).
- **Wiring**: `DetectionController.handle(_:)` calls `SoundController.trigger` first for every `TriggerEvent` (main actor, never throttled). Trigger → sound start 3–59 ms (first start of an engine ≈ 50 ms, then 3–10 ms).
- **UI**: side panel **Alarm** section (Armed switch, Output picker with "(not connected)" entries, fallback warning, Sound On / mute 15 min / 1 h / until re-armed, Stop Sound); per-zone **Sound** row (sound picker incl. Import…, volume, Play once / Repeat / Loop until Stop, times, gap, own Output or "Same as Alarm", Test Sound / Stop, which device it plays on); a big red **Stop Sound** over the preview while anything plays (drawn by hand so it stays red in an inactive window); **Alarm** menu (Arm/Disarm ⌘⇧A, Stop Sound ⌘., mute items); a **menu-bar bell with Stop/Disarm** that exists only while a sound plays; Settings → **Sounds**; status bar Armed/Disarmed (clickable), Muted, Playing, Output missing; zone rows show why a trigger was silent ("disarmed", "muted", "already playing").
- **tools/fake_speaker**: adds/removes a public CoreAudio aggregate device "NM Test Speaker" (wraps the built-in speakers) to test unplug/replug without hardware.
- Tests: 146 (+29): routing (default, chosen, fallback, switch back with a new device id, zone override, the real device list), schedule (once, repeat, loop limit), policy (disarmed, snooze, no stacking, mixing, one at a time), library (bundled tones 48 kHz ≤ 3 s, ids, path traversal, import copy/validation/too long/not audio), settings (Phase 3 file, round trip + clamping, bad fields keep the zone), speech rendering in the sandboxed host, real playback at volume 0 (repeat count timing, loop auto-stop at the limit, Stop within 0.3 s, same zone replaces, unreadable file fails).

Acceptance check:
- [x] **Each zone plays its own sound on the chosen device**: live over RTSP (people recording on the test server, Debug app, armed): `play OutsideShop “Two-tone doorbell” once on Mac mini Speakers, 4–49 ms after request`, `play MainGate “Triple beep” loop on NM Test Speaker, 28–35 ms after request` (MainGate's own output = the fake speaker, OutsideShop = global/system default). No USB/AirPlay speaker is attached to this Mac (outputs: Mac mini Speakers, CB272K HDMI, BenQ DisplayPort, Camo virtual), so the "chosen device" was the aggregate device, which goes through the same CoreAudio device path as a USB speaker. **Owner: please try once with a real USB/Bluetooth/AirPlay speaker.**
- [x] **Unplugging the device falls back**: during MainGate's loop, `fake_speaker remove` → `output removed: NM Test Speaker` → `moved to Mac mini Speakers (fallback)` 10 ms later; status bar "Output missing" (window capture); `fake_speaker add` → `moved to NM Test Speaker` 33 ms later. A MainGate re-trigger during the loop logged `already playing` (no stacking); the loop auto-stopped at exactly 40.0 s (safety limit set to 40 s for the test).
- [x] **No microphone permission ever requested**: TCC log over 3 h has 0 microphone lines for NotifyMotion; entitlements still exactly the five (Release checked), Info.plist has only the camera + local-network strings; the player never touches `inputNode`; speech rendering is output only.
- CI had been red since Phase 3: a grayscale-conversion line in `ZoneEngineTests.swift` timed out in the runner's (older) Swift type checker; split into three lines.
- Also: ⌘. stopped a loop (`stop all sounds`), the menu-bar bell existed while playing and was gone after Stop, ⌘⇧A disarmed (next trigger `disarmed`) and re-armed (System Events keystrokes). App CPU 13.1 % (Debug, 5 detect fps, armed, sounds playing now and then; Phase 3 12.1 %, ±2 noise). 0 unredacted credentials in the last hour of logs. The owner's settings.json was backed up before the live tests and restored afterwards (disarmed, both zones on the default doorbell until you pick sounds).

### Phase 3 — Zones, tracker, pigeon defence (2026-11-29)
Done:
- **Model** (`Sources/Zones/`, `Sources/Settings/FilterSettings.swift`): `Zone` (max 2: name, colour, enabled, ≤ 12 normalised points, feet / any-overlap rule, optional overrides for confidence, min height, persistence, dwell, cooldown), `IgnoreMask` (max 4), `LearnedFalsePositive`, `FilterSettings` with every default from DETECTION_AND_PIGEONS.md + night profile + ROI. In `AppSettings` with tolerant per-field decoding and clamping (Phase 2 files load unchanged). Polygon geometry (even-odd, any-overlap, simplicity, IoU).
- **Engine** (pure value types, time from frames): `PersonFilter` (L3 minScore, L1 masks by feet point, L2 area/height/aspect in pixels, L5 bird veto) → `Tracker` (greedy IoU ≥ 0.3, dies after 1.5 s, median of last 5, stationary anchor) → L7 learned FPs (IoU ≥ 0.6 and not moved) → `ZoneEngine` (consecutive frames in zone, dwell, stationary ≥ 5 min stops re-triggers, cooldown 30 s / re-arm after 5 s empty, zones independent) → `DetectionEngine.evaluate` (second-look requests, one per track; failed → retry after 3 s) → `TriggerEvent`. A zone without an override still applies the global min height when another zone lowers it.
- **Pipeline**: `FrameProcessor` (live + replay): chroma night check 1 Hz, ROI crop around the zones from the **main-stream frame** when detecting on the sub-stream, model, engine, second look on a full-resolution crop, `TRIGGER` log lines + a per-minute reject-count line. No sound yet: the zone flashes 3 s, side panel shows last trigger + count, status bar shows the last trigger.
- **UI**: zone/mask editor on the preview (`ZonesNSView` + pure `PolygonEditor`: click points, click the first point / Return to close, drag on an empty canvas = rectangle, drag points, click an edge to insert, Delete removes, Esc cancels; banner with Done/Cancel). Side panel: zones (name, colour, on/off, edit, delete, Rules with per-zone overrides + **Calibrate size**: 5 s of measurements → median height → suggests ½), ignore masks. Overlay: green = counts in a zone, grey = ignored; debug shows the reason (e.g. `too short-lived (1/3 frames)`, `median 0.62 < 0.70`, `cooldown`), birds, the detect region, and HUD lines for second looks / triggers / day-night + chroma. **Settings → Advanced** lists and edits every filter default (+ Restore Defaults, learned-FP count + Clear, night mode). Status bar: **Night mode**.
- **Night/IR**: chroma RMS from the CbCr plane, night < 1.5 for 10 s, day > 2.5 for 10 s, first reading decides; night adds +0.05 threshold, +1 persistence frame, own min height.
- **tools/replay** (own scheme, not sandboxed, not shipped): runs `FrameProcessor` over stills and clips, emulating the 640×360 sub-stream with main-frame crops; per-file and per-folder reject counts, second looks, night frames, triggers; `--settings`, `--whole-frame`, `--set`, `--verbose`, `--dump`. `make_stream.swift` takes a video file so the app can watch a real recording over RTSP.
- Tests: 117 (+47): geometry, every filter layer, tracker, zone engine (persistence, flicker, median, overrides, dwell, both re-arm paths, stationary, second look pass/fail/retry/off, L7, bird veto, night profile, disabled zones/masks, pigeon-shaped boxes), ROI/second-look crops, night hysteresis, chroma on colour vs grayscale photos, settings round-trip/tolerance, polygon editor, overlay styles, and end to end with the real model (people in a zone → 1 trigger on frame 3 after a passing second look with an ROI crop; pigeon photo → 0; zone elsewhere → 0).

Replay on the owner's samples (`tools/replay/run.sh`, defaults, 5 fps, 640×360 detect + 1080p crops). Zones for the clip view (git-ignored `samples/replay-settings.json`): Courtyard floor + Street beyond the gate.
| Input | Zones | Frames | Person boxes | Counted | Rejected (layer · reason · count) | 2nd look pass/fail | Triggers |
|---|---|---|---|---|---|---|---|
| pigeons clip (28 s, pigeons flying at the lens) | whole frame | 140 | 4 (max 0.47) | 0 | L3 lowScore 4 | 0/0 | **0** |
| same, L3 opened (minScore = threshold = 0.25) | whole frame | 140 | 4 | 0 | L2 wrongShape 4 | 0/0 | **0** |
| same, L3 + L2 opened | whole frame | 140 | 4 | 0 | L4 notPersistent 4 | 0/0 | **0** |
| people clip (68 s) | whole frame | 340 | 162 (max 0.94) | 101 | L3 lowScore 41, L3 notConfirmed 13, L4 notPersistent 7 | 2/0 | 2 |
| people clip | Courtyard + Street | 340 | 162 | 79 | L3 lowScore 41, L1 outsideZones 26, L3 notConfirmed 9, L4 notPersistent 8 | 2/0 | 2 (Courtyard 4.8 s, 19.4 s) |
| people clip | Street only (ROI crop used) | 340 | 37 | 2 | L3 lowScore 8, L1 outsideZones 15, L3 notConfirmed 10, L4 notPersistent 2 | 2/0 | 2 (Street 30.2 s, 53.6 s) |
| empty / night stills | whole frame | 5 / 5 | 0 / 0 | 0 | none | 0/0 | 0 / 0 |
| night still, grayscale copy (IR stand-in) | whole frame | 5 | 5 (low) | 0 | L3 lowScore 5 | 0/0 | 0 (night profile 5/5 frames) |
Tuning outcome: **the documented defaults stay** — they give 0 pigeon triggers with two layers to spare and catch every person who walks into the courtyard (both triggers checked on `--dump` frames). The man outside the gate is seen through the bars (scores 0.27–0.73 flickering): with both zones the ROI covers the whole frame and he never gets 3 steady frames; with the street zone alone the 1080p ROI crop catches him, and `--set minScore=0.4 --set threshold=0.6` catches him too while pigeons stay at 0 (L2 takes over). Chroma: colour samples 2.8–6.0, grayscale 0.0.

Acceptance check:
- [x] **Walking into zone 1 fires zone-1 events only, both zones independent**: live over RTSP (people recording looped through the test server, Debug app, Courtyard + Street zones): `TRIGGER Courtyard` when the woman enters the courtyard (second look 0.90–0.93 on 210–223 × 461–513 crops of 1920×1080), never Street for her; Street fired on its own while Courtyard was in cooldown. Window capture shows green `person 86% · cooldown` in Courtyard and grey `person 89% · too short-lived (1/3 frames)` at the gate. Unit tests `zonesAreIndependent`, `personInBothZonesFiresBoth`, `firesAfterPersistenceFramesInTheRightZoneOnly`. Note: during the live run someone redrew both zones in the editor and set Courtyard's confidence to 55 %, so the editor was used for real; those settings were left as they were.
- [x] **Pigeon test set → 0 triggers**: the owner's pigeon clip, whole-frame zone, 0 triggers (also with L3, then L2+L3 opened), pigeon fixture photo end to end 0, synthetic pigeon-shaped boxes 0.
- [x] **All filter defaults visible in Settings → Advanced**: every `FilterSettings` field (L2–L8, tracker, ROI, night) is a row there, with Restore Defaults.
- Also: app CPU 12.1 % (Debug, 5 detect fps, zones + second looks, test server 1080p + 640×360); 0 unredacted credentials in 2 h of logs; Release build OK; entitlements unchanged.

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
- **Camera login in the Keychain, opt-in** (owner approved 2026-11-29): an alarm stuck at the login sheet after a power cut is a real gap; off by default because the camera login opens the live video. One item for username + password so a later username change can't pair with a stale password.
- **Tapo password in the Keychain** (owner approved 2026-11-29, exception to CLAUDE.md rule 2): an alarm siren that needs the password typed after every restart would fail silently after a power cut. Off switch = memory only. Login keychain generic password, no entitlement (the data-protection keychain needs a team ID). Ad-hoc builds: after an update macOS may ask once to allow access (listed in PERMISSIONS_AND_PRIVACY.md). No new entitlement, no new framework prompt; the Local Network string now mentions the hub.
- **H200 (HTTPS + AES) only, IP typed in, no discovery** (owner agreed): discovery is UDP broadcast (needs `network.server` for replies); H100 uses KLAP over HTTP, a separate transport (backlog).
- **Hub rings with the zone's sound, not instead of it**; per-zone switch default on; the duration is the hub's own timer, so a quit app can't leave it ringing for more than 5 min.
- **`files.user-selected.read-write` replaces `read-only`** (Phase 5, asked the owner): Export… writes into a folder the user picks in a panel; read-write includes the read the sound import needs, so the app still has exactly five entitlements and no prompt.
- **Export = a folder panel, not one save panel per file** (Phase 5): exports any selection at once (full frame + crop each, readable names, " 2" suffix on clashes).
- **Snapshot from the main-stream frame nearest in time, from a 0.4 s ring** (Phase 5): the trigger is ready 10–30 ms after the detect frame arrives, so 0.4 s is plenty; each kept frame holds a decoder buffer (~3 MB at 1080p), so the ring is short and only on the main hub. CPU effect within noise.
- **Render off the main actor, write files before the index** (Phase 5): rendering costs 40–50 ms in Debug; a crash between the two leaves files that `reconcile` deletes at the next launch.
- **JPEG quality 0.8, no metadata** (Phase 5): 0.7 saved only ~11 % on the owner's noisy camera picture and 0.6 softened it visibly; ≈ 0.8–0.9 MB per event, 2,000 events ≈ 1.7 GB (the size is shown in Settings → Library and the window footer).
- **Retention: either limit can be off, never both** (Phase 5): unlimited would fill the disk. Runs at launch, hourly and after saves that exceed the count.
- **"Not a person" is undoable and stored with its snapshot id and zone** (Phase 5) so Settings → Library can show what each learned box was; deleting the snapshot (or retention) keeps the box.
- **Large view is a sheet** (Phase 5): its ~250 ms open/close animation blocks main-queue work in AppKit's nested run loop (a trigger arriving then would sound up to ~0.25 s later); acceptable for a viewer, could become a separate window if needed.
- **Main-thread monitor is opt-in** (`NOTIFYMOTION_DEBUG_HANGS=1`, Debug only): the owner runs Debug builds; no extra wakeups by default.
- **Spoken alerts are rendered on the user's Mac at first use, not shipped** (Phase 4): Apple's system-voice licence doesn't allow redistributing their output, so `tools/make_sounds` makes only the 7 tones; `SpeechRenderer` writes "Person detected" / "Zone one" / "Zone two" into the container the first time a zone uses one (output-only `AVSpeechSynthesizer.write`, no permission). PRD §5.1 updated.
- **Disarmed = detection keeps running, no sound** (Phase 4, Q11 default): the overlay, zone flashes and trigger log still work, so zones can be tuned while disarmed. Arm state is saved (first launch: disarmed). Re-arming ends any snooze; disarming stops playing sounds.
- **Mute/snooze is in memory only** (15 min, 1 h, until re-armed); a relaunch un-mutes. Test Sound plays even when disarmed or muted (it's explicit).
- **Loop mode uses the zone's gap too** and stops by itself after the safety limit (default 2 min, Settings → Sounds); a long sound is cut at the limit.
- **One engine per device, started on demand and stopped after 30 s idle**: a running engine keeps the output device awake for nothing; the first start costs ≈ 50 ms, inside the < 1 s budget.
- **Rerouting restarts the current play from the start** on the new device (no position carry-over): simpler, and an alarm sound is short.
- **Menu-bar Stop = a status item that appears only while a sound plays** (`MenuBarExtra(isInserted:)`); the permanent menu-bar extra with armed state is Phase 6 (Q5).
- **Imports ≤ 30 s / 50 MB** (decoded into memory and preloaded); the file name in the container is `<uuid>.<ext>`, so a settings file can never point outside the Sounds folder.
- **ROI and second look use the main-stream frame** (Phase 3): the 640×360 sub-stream has no detail to gain from a crop; the 1080p main stream is decoded for the preview anyway, so the newest main frame (≤ 0.5 s apart) is cropped and the sub-stream only sets the cadence. Measured: with the street zone alone the crop turns a flickering 0.3–0.7 person behind the gate into two triggers.
- **ROI headroom 35 % of the frame height above the zones**: zones are drawn on the ground; without headroom a person at the far edge of a zone would be cut off at the crop and fail the height/shape checks.
- **Rejected boxes don't enter the tracker** (except Layer 7, which needs the track's stillness): a missed frame resets persistence, so a box that only passes now and then never fires. Persistence = consecutive frames, strictly.
- **Re-arm = empty for `rearmAfter` OR cooldown expired** exactly as written; the stationary rule (5 min) stops a person standing still from re-firing every 30 s.
- **Second look once per track**: pass is remembered for the track; a fail blocks it and retries after 3 s (a pigeon track can't cost an inference per frame).
- **Zone overrides are optional fields** (nil = Settings → Advanced value), so changing a default affects every zone that hasn't been customised; "Use Defaults" clears them. A zone may *lower* the min height: the per-frame filter uses the smallest, each zone checks its own.
- **Night = chroma RMS from neutral, not variance**: IR frames sit at Cb = Cr = 128; colour scenes with a white-balance tint have an offset as well as spread. Thresholds 1.5 / 2.5 with a 10 s hold.
- **Grey boxes always shown, reasons only in debug** (PRD §3); low-score boxes only in debug. Without zones every person is grey.
- **tools/replay is a separate unsandboxed CLI target** (the sandboxed app can't read `samples/`); it compiles the `.mlpackage` at runtime and shares `FrameProcessor` with the app.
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
- **`START_HERE.md` git-ignored**: it is a local kickoff note with a local home-folder path, and it is not in the target repo layout.
- Defaults used for unanswered questions: Q5 (menu bar), Q6 (output device), Q7 (credentials), Q8 (retention), Q11 (arming), Q12 (no Developer ID → ad-hoc signing). They matter in later phases.

## Known issues / tech debt
- **CoreAudio listener leak** (Phase 6 soak): `leaks` grows from 1 to 148 small blocks (9.5 KB) in 43 min, mostly `ListenerBinding` / `ParameterListenerBinding` inside CoreAudio, probably one set per AVAudioEngine start/stop (engines stop after 30 s idle). Harmless in size; check with `MallocStackLogging` whether our code can avoid it (keep the engine, or reuse it).
- **Frame pipeline isn't allocation-free**: vImage scalers allocate 4 transient buffers per frame (see Phase 6); footprint is flat.
- The live soak was 43 min, not 24 h (owner's choice); a 24 h run on the final build with the hub set up is still worth doing.
- **Not clicked by Claude** (keystrokes only, no AX elements): the final Delete in the confirmation, Settings → Library (steppers, Remove, Clear All), zone/date filter pickers, the inspector and context-menu buttons, Show in Finder, dragging a thumbnail out. Their code paths are unit-tested or shared with the keyboard paths that were driven; please click them once.
- One System Events run sent arrow/Delete/Return keys to the Claude app instead of NotifyMotion (it wasn't frontmost); every later script activated NotifyMotion first.
- **Sheet animations pause main-queue work ~250 ms** (large view open/close; the login sheet too): a trigger in that window plays up to ~0.25 s later (still < 1 s).
- **Snapshot size ≈ 0.8–0.9 MB** at 1080p (2,000 ≈ 1.7 GB): lower `SnapshotRenderer.jpegQuality` or the count if disk matters.
- The confirmation dialog's Delete has no Return default (macOS keeps destructive buttons off Return): mouse or Tab + Space (with Full Keyboard Access).
- **No real USB/Bluetooth/AirPlay speaker tested yet**: device loss was tested with `tools/fake_speaker` (a public aggregate device) on this Mac. AirPlay outputs show as one CoreAudio "AirPlay" device; picking a specific AirPlay receiver happens in macOS's Sound settings, not in the app.
- **Test Sound, Import… and the per-zone pickers were not clicked by Claude**: System Events sees no SwiftUI accessibility elements in the window, so only the keyboard shortcuts were driven. They call the same code paths the triggers and unit tests use; please click them once.
- The app makes an Accessibility TCC preflight (`TCCAccessRequest for kTCCServiceAccessibility`, no prompt) on every launch since Phase 0; it comes from a system framework, not from NotifyMotion code. Watch for it in Phase 6's fresh-account test.
- **One ROI for both zones**: when the two zones are far apart (e.g. courtyard + street), their union covers ~ the whole frame and no crop happens, so far/occluded people get only 640×360 detail. Per-zone crops (one inference per zone) are in the backlog.
- **People seen through the gate bars** score 0.3–0.7 frame to frame and may not trigger with the default 0.50 / 0.70 unless the ROI crop applies (see the Phase 3 replay table). The owner can lower the street zone's confidence (per-zone override); the per-frame minScore is global.
- **No real IR sample yet**: `samples/night/` is a low-light *colour* frame (chroma 2.8 → day profile). The night detector was checked on a grayscale copy and unit tests; please add an IR snapshot to tune `night.minHeight`.
- Zone/mask editing was checked by unit tests of `PolygonEditor` and by window captures while someone used it; Claude could not click in the app itself.
- The app's settings.json now holds two zones drawn for the test recording's camera view (from the live test); the camera framing on 2026-11-29 differs from the 2026-11-10 recordings, so redraw them on the real camera.
- **Core ML converts the BGRA input to planar float on the CPU** (`vConvert_ARGB8888toPlanarF`, ~2 ms CPU per inference, the largest remaining detection cost) and runs a small part of the graph on CPU (BNNS). Avoiding it needs a re-converted model (e.g. FP16 multi-array input). Not worth it at 5 fps (see backlog).
- **ROI crop vs the sub-stream**: detection runs on the 640×360 sub-stream when it exists, so a zone crop (min 640 px) gains nothing there. For small far people Phase 3's ROI crop / second look needs main-stream (1920×1080) frames. `ModelRunner.detect(_:crop:)` already supports crops.
- Webcam C922 at 1920×1080 costs pre 2.6 ms (scaling 1080p planes); still the "C922 delivers 1080p" item below.
- App CPU before detection isn't isolated: Phase 1 measured 2.4 % (720p + sub, Debug, by a different method); Phase 2 measured 8 % on the 720p synthetic stream at 2 detect fps. The Release build's CPU wasn't measured directly (it needs the login sheet); the -O build stands in for it.
- A test server left over from an earlier session can still hold port 8554; start a second one with `--port 8574 --control-port 8575`.
- Debug builds aren't hardened-runtime signed (see Decisions). FFmpeg is now static, so nothing is embedded; Release is checked (5 entitlements, `runtime` flag, only system dylibs).
- C922 delivers **1920×1080** frames although the session preset is 1280×720 (log `webcam live: 1920x1080`). Harmless for the preview; Phase 2 letterboxing handles any size. If CPU matters, pick the 720p `activeFormat` explicitly.
- Camera permission (TCC) for ad-hoc builds is tied to the code signature, so a rebuilt app may ask again.
- Each sub-stream probe opens one extra RTSP session for ≤ 5 s.
- The model is valid at 640×640 only: anchors/strides are baked in at trace time. A 320 model needs a second conversion (`convert.py --imgsz 320`); benchmarked in Phase 2, not bundled (see Decisions).
- `people_pigeons` has one low-score box that moves 7.8 px between FP32 and FP16; Swift tests compare against `expected_coreml`. End to end (ImageIO + vImage vs OpenCV) only low-score boxes differ (see the Phase 2 table).
- `TabView` uses the macOS 15 `Tab` API, so the deployment target can't go below 15 without changes (fine, it's 15).
- Xcode test runs log harmless `com.apple.linkd.autoShortcut` connection errors (App Intents, not used).

## Ideas / backlog (not in current scope)
- Replay the three Sensitivity presets on more owner clips, especially moments where SecuritySpy fired and NotifyMotion didn't (or later).
- Tapo H100 hub (KLAP transport over HTTP, python-kasa `klaptransport.py`).
- Tapo hub: ring only while armed at night / per-zone siren sound / ring a Tapo camera's own siren (same smartcam protocol).
- Event clips (pre-roll ring of compressed main-stream packets, passthrough MP4) — discussed 2026-11-29, not now; would relax hard rule 5.
- Large view as its own window instead of a sheet (no animation pause, can sit beside the main window).
- Library search by time-of-day, "Not a person" filter, per-zone retention.
- Snapshot sequence (2–3 frames around the trigger) from the same ring buffer, still no video.
- Keep a running engine (silence) while armed for Bluetooth speakers that cut the first half-second after sleeping; measure first.
- Per-zone "Test" from the Alarm menu; a volume preview while dragging the slider.
- See Phase 7 in docs/PHASES.md.
- Developer ID signing + notarisation (no Gatekeeper step) if a paid Apple account is ever available.
- Release CI job that builds the DMG on a tag.
- Optional "remember username" (QUESTIONS.md Q7) — not done, default is nothing saved.
- RTSP over UDP / multicast would need `network.server`; only if a camera can't do TCP (ask first).
- Re-convert the model with an FP16 multi-array (or planar) input so Core ML skips its CPU BGRA→float conversion (~2 ms CPU per inference); the letterbox would write FP16 planes directly.
- Interpolate/track boxes between detections so the overlay follows a walking person smoothly at 25 fps.
- Per-zone ROI crops (one inference per zone when zones are far apart) — Phase 3 known issue.
- Track birds too (debug overlay trails; "bird left the zone" stats for Phase 7).
- Calibrate size from a saved snapshot (after Phase 5).
