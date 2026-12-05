# Decisions (still in force)

Why things are the way they are. Check here before "simplifying" something that looks odd.
One line each; history is in git.

## Product / scope
- **SecuritySpy re-stream only** (owner, 2026-11-30): the camera keeps one connection (SecuritySpy's). A URL without `cameraNum=` is refused; old direct-camera settings fall back to the default `localhost:8000` URL and the login sheet asks.
- **No webcam** (owner, 2026-11-30): removes the Camera and USB entitlements entirely.
- **Personal use, simplified** (owner, 2026-11-30; the plan ran in 6 batches, `git show 790ade7:docs/SIMPLIFY.md`; tag `pre-simplify` = before): one zone + one line, the short chain below, Mac sound only, 2 entitlements. No releases/DMG and no Getting Started guide (a first launch shows the login sheet); build Release and copy it to /Applications. The repo stays public, so LICENSE, notices, SPDX headers and the About credits stay.
- **Tapo hub siren removed** (owner, 2026-11-30): the H200 has no static-IP setting, the router (Jio) allows no DHCP reservation, so the hub's address changed and the siren silently stopped. Alerts are Mac speakers only. Old settings need no conversion (tolerant decoding ignores `tapo` / `ringsHub`); its Keychain item was deleted at launch until the Keychain was dropped (same day). The code is in git history before this change.
- **One stream, no detect stream** (removed 2026-11-30, simplification Batch 4): the second look needs the full frame anyway, and a smaller second stream made SecuritySpy re-encode. Decode cost is set by the camera's frame rate instead (10–15 fps is enough).
- **Disarmed = detection keeps running, no sound** (zones can be tuned silently). Arm state is saved; mute/snooze is memory only. Test Sound plays even when disarmed/muted.
- **Snapshots only for events whose sound actually plays** (disarmed/muted/already playing → none).
- **Settings apply on Save** (owner chose Save over instant apply): one `SettingsDraft` per page; the zone's shape and Delete Zone, Arm/Mute/Stop, Connect… (login sheet) is an immediate action, not draft fields. Detection and Alarm use **tabs within one page** (one draft, one Save) rather than more sidebar pages (owner, 2026-11-30); the trigger sounds live on the Alarm page only.

## Credentials
- **SecuritySpy URL saved whole, token included; no Keychain** (owner, 2026-11-30; replaces opt-in Keychain storage of the API key): SecuritySpy runs on this Mac (localhost), and a resource token is scoped to this one stream URL, so on disk it is worth little more than the URL itself. The Keychain cost more than it protected: every ad-hoc Release rebuild changed the signature and re-prompted for the item, and a launch stuck at the login sheet after a power cut is an alarm that doesn't ring. Personal use, one Mac account. The token stays out of logs, About, error text and the UI (`auth=***`).
- In memory the token is kept apart from the URL (`RTSPSettings.key`) and joined only in `RTSPSettings.encode` and at connect time, so the many places that show or log `rtsp.url` can't leak it.
- **Keychain migration removed** (owner, 2026-12-01): from 2026-11-30 a key an older build had remembered in the Keychain was moved into settings.json once (gated on the old file's `rememberLogin: true`). The owner's settings.json was checked first: schema 5, no `rememberLogin` (the move had run). The code (`LegacyCameraKey`, `legacyRememberLogin`, the Security framework calls) is gone, so the app has no Keychain code at all. An old file that still says `rememberLogin` just shows the login sheet; an item left in the Keychain is never read again (`security delete-generic-password -s com.doomlord.NotifyMotion.camera` removes it). The code is in git history before this change.
- The app as unit-test host neither connects with the saved URL nor shows the login sheet: it reads the owner's real settings.json, and the sheet's focus-ring animation allocated during `SteadyStateTests`' process-wide count.
- No `.textContentType(.username/.password)` on the SecuritySpy login sheet (no AutoFill save offer for the token).

## Capture
- **FFmpeg statically linked**: ad-hoc builds have no Team ID, so hardened-runtime library validation rejects embedded dylibs; static keeps validation on. LGPL relinking covered by public source + `build.sh`.
- **RTSP over TCP only**: RTP over UDP needs bound ports → `network.server`.
- **`RTSPSource` publishes into a `FrameHub`** (sink-based) so preview and detection share one decode. Frames are NV12 (420v).
- **Snapshot frame = the detected frame itself** (the 0.4 s main-stream ring went with the detect stream: ~10 decoder buffers fewer held).
- **Preview pause by `NSWindow.occlusionState`** (closed, minimised and fully covered all report not visible): frames are dropped before a sample buffer is made; the boxes skip redraws and catch up when the window shows.

## Detection
- **Short chain: score 0.50 + feet in the zone + second look 0.60 + cooldown** (owner, 2026-11-30): on the owner's clips no pigeon scored above 0.47 as a person, so the extra layers (tracker, persistence, size, bird veto, masks, night profile, learned boxes, presets) only cost real people and time.
- **One zone, always orange** (owner, 2026-11-30): the second zone was unused. Old files keep their first enabled zone (its old "any overlap" rule is not carried over).
- **Zone rule: Feet inside (default) / Legs inside / Any overlap** (owner, 2026-11-30): feet only was too strict when feet are hidden (gate bars); "any overlap" was removed earlier because it let pigeons on the wall above count, so feet stays the default and the looser rules are opt-in. Legs = the bottom 40 % of the box (`ZoneRule.legsFraction`). No schema bump: `rule` is read tolerantly, missing = feet.
- **Second look must beat every animal** overlapping the person, not only birds (owner, 2026-11-30): a dog or a pigeon scored as both stays out. Until 2026-12-01 the crop's postprocess kept only person + bird, so the "every other class" rule only ever saw birds. Since then the second-look crop keeps **person + COCO's animals** (ids 14–23: bird, cat, dog, horse, sheep, cow, elephant, bear, zebra, giraffe; `DetectionClass.secondLookKept`), **not all 80 classes** (owner, 2026-12-01): a bicycle, motorbike, backpack or umbrella over a person would otherwise veto a real alarm. An anchor whose best class is anything else is still dropped. The whole-frame detect keeps person + bird as before. Replay on the owner's clips was identical before and after.
- **Cooldown is per trigger (the zone's own, default 30 s; the line's own, default 10 s); the 3 s second-look retry is a constant**: nobody tuned it. Re-arm when empty became a per-zone setting (owner, 2026-11-30; default 5 s as before, 0 = off).
- **Line crossing (Batch 2)**: the tracker exists only for the line (the zone needs none). A track's "previous point" is its last feet point *off* the line, so standing exactly on it and stepping off still counts once. A direction is used up per track only when it **fires** (a crossing in the cooldown or with a failed look isn't), so the cooldown is what stops jitter; a failed second look blocks that track's re-checks for 3 s instead (no inference per frame for something hovering on the line). The zone and the line share one second look when they pick the same box.
- **Second-look sizes are constants** (padding 0.3, min 160 px): never changed from the defaults. It crops the detected frame itself (one stream).
- **Detection always runs on the whole frame** (owner, 2026-11-30; the ROI crop around the zone and the line is gone): when the line was deleted for a while, the crop shrank to the zone and people at the gate and on the street were no longer detected at all. On the owner's clips the whole frame finds the same people as the zone + line crop (212 person boxes; a zone-only crop found 169) and the zone's and the line's triggers and scores are unchanged, so the crop bought nothing here. Inference cost is the same (the model input is 640 either way).
- **Line sides: A = left of P1 → P2 on the picture**, so the labels follow how it was drawn. The line got no settings-schema bump: `line` is a new optional key, read tolerantly.
- **Model 640 on `.all` (Neural Engine)**; 320 not bundled (halves pixels on far people — exactly what separates people from pigeons); yolov9-t not needed (~5 ms CPU per inference at 640).
- **Model scales pixels by 1/255 internally**; Swift feeds a 640×640 BGRA buffer directly.
- **Conversion = custom trace + `coremltools.convert`** (the repo's export.py only writes legacy `.mlmodel`). Pinned torch 2.7.0 / coremltools 9.0 / Python 3.12; reproducibility checked via `weight.bin` hash.
- **Post-processing in vImage/vDSP, not hand SIMD / generic loops**: the owner runs -Onone Debug builds, where generic Swift is 10–20× slower.
- **`ModelRunner` = actor on its own serial dispatch queue** calling synchronous Core ML (async variant needs sending non-Sendable `MLModel`; blocking a cooperative thread stalls others).
- **Overlay = Core Animation layers fed directly**: SwiftUI invalidation re-laid-out the window at ~10 ms main-thread per update.
- **Second look on the zone's best person (and the line's best crosser) only**; a fail blocks re-checks for 3 s while someone is still inside (a pigeon mustn't cost an extra inference every frame).
- **The zone's min confidence is optional** (nil = the global one).
- **Fixture rule**: best class per anchor, keep ≥ 0.25 if person/bird, class-wise NMS 0.45 (YOLO's own behaviour). Fixture images are CC0 Wikimedia photos, never `samples/`.
- **`tools/replay` is an unsandboxed CLI target** sharing `FrameProcessor` (the sandboxed app can't read `samples/`); Settings imports nothing from Audio/Library so replay stays small.

## Audio
- **One AVAudioEngine per device, started on demand, stopped after 30 s idle** (a running engine keeps the device awake); first start ≈ 50 ms.
- **Rerouting restarts the sound from the start** on the new device.
- **Built-in tones only** (owner, 2026-11-30): spoken alerts and sound import removed (import needed the file entitlement); old ids fall back to the doorbell, their files stay in `Sounds/` unused. A custom sound is added by bundling it as one more built-in tone (the owner's "Modern buzzer", same day), not by an import: no entitlement.
- **Play once / Loop until Stop, fixed 1 s loop gap** (owner, 2026-11-30): "repeat N" and the gap setting were never used; loop stops at the safety limit (default 2 min). **Play twice** added 2026-12-03 (owner), same 1 s gap.

## Library
- **No file entitlement** (owner, 2026-11-30): snapshot Export, sound import and Export Diagnostics were the only users of `files.user-selected.read-write`, so all three went with it. Show in Finder (`NSWorkspace.activateFileViewerSelecting` on the container) and drag-out need no entitlement.
- **Render off the main actor; write files before the index**; `reconcile` at launch cleans either half.
- **JPEG 0.8, no metadata**. Retention: either limit can be off, never both.
- **SwiftData `SnapshotRecord` keeps `notPerson` and `isNight`** (always false for new snapshots; neither is read or shown since 2026-12-01, when the Library dropped the "· night" label on old snapshots at the owner's request; `zoneID`/`zoneName`/`zoneColor` name the zone or the line): dropping them would need a store migration for no gain.
- Large view is a sheet (accepted ~250 ms animation pause).

## Settings / app
- **Tolerant per-field decoding; old files are converted inside the decoder** (schema < 5 → `convertedZone`), with a `settings.v<N>.json` backup first. The step-by-step migrations of schemas 1–4 were removed (owner, 2026-11-30): only the owner's schema 4 file mattered.
- **Settings saves go through one serial queue** (older snapshots used to win races).
- **Debug test URL is session-only**: saves keep writing the real camera.
- **Debug-only clip playback by drag and drop, no file entitlement** (owner, 2026-11-30): to test the zone and the line on recordings in the real app. A drop is the user's own choice of file, so the sandbox hands the app read access with the drop; an Open panel would need `files.user-selected.read-only` (a 3rd entitlement, declined). AVAssetReader reads the file (AVFoundation *file* decoding, not capture, so no camera prompt). Compiled out of Release. Settings and the saved camera are untouched; triggers do play and save snapshots, like the camera.
- **Main-thread hang monitor opt-in** (`NOTIFYMOTION_DEBUG_HANGS=1`).

## Build / signing
- **Ad-hoc signing, no notarisation** (no paid Apple account). Hardened runtime on Release only; Debug keeps Xcode's default so the test bundle can be injected.
- `START_HERE.md` is local-only (git-ignored).
- **Release is universal (arm64 + x86_64)** (owner, 2026-12-05: to run on an Intel Mac with macOS 15). `project.yml` no longer sets `ARCHS` (Xcode's recommendation, now taken); `xcodeVersion` keeps the other recommendations from reappearing after every regenerate. The FFmpeg xcframework already had an x86_64 slice. Build Release with `-destination 'generic/platform=macOS'`, else `xcodebuild` builds only the host chip. On Intel there is no Neural Engine: Core ML runs YOLOv9-s on CPU/GPU (much more CPU), and HEVC needs a ~2017+ Intel chip for hardware decode. Swift's `Float16` type doesn't exist on x86_64, so the one test that uses it is `#if arch(arm64)`; app code converts FP16 with vImage.
