# Architecture

```
 SecuritySpy RTSP ──▶ RTSPSource ──▶ FrameHub (main, latest frame) ──▶ PreviewView (AVSampleBufferDisplayLayer,
   (one URL)                                     │                        paused while the window is hidden)
                                                 └──────────────────────┐
                                                                        ▼
          DetectionPipeline (actor, throttled, never queues) → FrameProcessor:
            whole frame → ModelRunner (Core ML) → YOLOPostprocess
            → DetectionEngine: score + in the zone by its rule (ZoneState) / feet crossing the line (LineState)
              → second look → cooldown → [TriggerEvent]
                                                                     ▼
          DetectionController (main actor) ── overlay layers (≤ 10 Hz)
              └─ for each event: SoundController.trigger ──▶ SoundPlayer (device X)
                                     └─ if it plays: LibraryController.capture ──▶ SnapshotStore (JPEG + SwiftData)
                                                     CameraController.triggerSecuritySpyRecording (opt-in) ──▶ SecuritySpyTrigger (HTTP ++triggermd, detached task)
```

## Capture (`Sources/Capture`)
- `RTSPSource` (`start(onState:)`, `stop()`) publishes decoded frames into the `FrameHub` it was created with; state (connecting / live / reconnecting / failed(reason)) via callback.
- `SecuritySpyTrigger`: builds `http://host:port/++triggermd?cameraNum=&auth=` from the stream URL and key (pure, tested) and sends one GET on an ephemeral `URLSession` (3 s, no redirects, no cache/cookies); logs OK / the failure, never the URL. Called by `CameraController.triggerSecuritySpyRecording` from `AppModel`'s `onTrigger` after `SoundController.trigger` returned "played".
- `Frame { pixelBuffer (NV12 420v, IOSurface), receivedAt }` — all timing uses `receivedAt`.
- `FrameHub`: latest-frame slot + fps meter; `observe {}` (synchronous, preview) and `frames()` (1-frame-buffer `AsyncStream`, detection). One hub: the snapshot is the detected frame itself.
- **RTSPSource**: generic RTSP client. FFmpeg `libavformat` (TCP interleaved, video track only) → Annex-B access units → AVCC → `VideoDecoder` (VideoToolbox, format description from SDP or in-band SPS/PPS/VPS, rebuilt on change). Own thread; interrupt callback enforces 5 s open / 5 s silence; back-off 1/2/5/10/30 s; auth failure on a never-working token → login sheet at once; Local Network denial via `NWPath.unsatisfiedReason`. FFmpeg log lines go through a redacting callback.
- **RTSPURL**: SecuritySpy rules (`sanitizeSecuritySpy`: `cameraNum=` required, `auth=` key extracted, `user:pass@` dropped), credential injection in memory, redaction (`redacted(url, credentials)`, compiled regex), back-off table.
- **ClipSource** (Debug builds only, `#if DEBUG`): a video file dropped on the main window, decoded with AVAssetReader to the same NV12 IOSurface frames, paced at the clip's timestamps, published to the same hub, looping with a 2 s gap without frames (the line tracker forgets before the jump back). Same `start(onState:)` / `stop()` shape as `RTSPSource`.
- **CameraController** (App, main actor): owns the source and its hub (`previewHub`); at launch connects with the saved token, else (or after a 401) the login sheet; the one-time Keychain migration; Debug test URL (session only, `savedRTSP` keeps the real URL and token for saves); Debug `playClip(_:)` swaps the camera for a `ClipSource` until `retry()` (right-click → Back to Camera).

## Detection (`Sources/Detection`)
- **ModelRunner**: actor on its own serial dispatch queue; loads the bundled `yolov9-s.mlpackage` (`.all` compute units); `detect(_:crop:)` returns full-frame normalised boxes; postprocessor built from the label count; output written into a reused FP16 IOSurface `MLMultiArray`.
- **Letterboxer** (vImage): crop + scale NV12 planes, YCbCr→BGRA (601/709 from attachments) into a padded 640×640 pool buffer.
- **YOLOPostprocess**: `[1, 84, N]`, vImage/vDSP for FP16→Float, max, argmax; best class must be person (0) or bird (14), ≥ 0.25 → class-wise NMS 0.45 → map back from letterbox/crop. Matches the Python fixtures.
- **Regions**: second-look crop (box + 30 %, min 160 px) and verdict (person ≥ threshold and above every other class overlapping it). Constants, not settings.
- **DetectionEngine** (pure Swift, unit-tested, details in DETECTION_AND_PIGEONS.md): `update` judges each person box (`Rejection`: low score / outside the zone / not crossing the line / second look failed), picks the zone's best person and the line's best crosser, `secondLookRequests` says what to re-check (one look when both are the same box), `resolve` takes the verdicts and returns the events (a line event carries its `crossing`). `ZoneState` holds the zone's cooldown, the re-arm when empty (the zone's `rearmAfterSeconds`) and the 3 s second-look retry; `LineState` the line's tracker, crossings, per-track used directions and cooldown. Time comes from frames, so `tools/replay` is deterministic.
- **FrameProcessor** (shared with `tools/replay`): whole-frame detect → engine → second-look detects → events; logs second looks, triggers and once-a-minute reject counts.
- **DetectionPipeline** (actor): reads `previewHub.frames()`, `DetectThrottle` (2–15 fps, default 5, steady cadence, drops frames > 1 s old), attaches the detected frame to events (snapshot source), EMA stats.
- **DetectionController** (App, main actor): pushes `EngineConfig` when settings change, feeds the overlay (`BoxesNSView`, Core Animation) directly, sends events to the main actor unthrottled (flash, last trigger, sound, snapshot); `cooldownUntil` per zone / line from each frame's `EngineOutput.zoneCooldownUntil` / `lineCooldownUntil` (assigned only when it changes) for the title-bar cooldown badges (redrawn once a second, only while one runs); `updateZone` / `updateLine` for shape edits.

## Zone, line (`Sources/Zones`) and editing UI
- `Zone` (normalised polygon ≤ 12 points, `Geometry.isValidPolygon`, `rule` (feet point / legs = bottom 40 % of the box / any overlap) for `contains`, optional `minScore`, `cooldownSeconds`, `rearmAfterSeconds` (0 = off), sound; always `Zone.color` orange), `Geometry` (area, point-in-polygon, box–polygon overlap, IoU, simplicity), `PolygonEditor` (pure editing state machine), `ZoneState` (cooldown / re-arm / retry).
- `CrossingLine` (P1 → P2 normalised, `Direction` both / aToB / bToA, side by the cross-product sign, `crossing(from:to:)` segment test, own `minScore`, `cooldownSeconds` 10, sound; always blue), `LineMarks` (arrow and A/B label positions, shared by the overlay and snapshots), `LineEditor` (two clicks or a drag, endpoint drag), `LineState` (greedy IoU / feet-distance tracker, crossings, cooldown). `AlarmSource` (id, name, sound) is what `SoundController` plays: the zone or the line.
- `ZonesNSView` (App, AppKit `draw(_:)`) on the main window shows the zone and the line and hosts both editors; clicks pass through unless editing. `ZoneEditorModel` (`begin(.zone(id?))`, `begin(line:)`, `finish`) is shared by the Detection page and the main window.

## Audio (`Sources/Audio`)
- **AudioDeviceList** / `AudioDeviceWatcher`: CoreAudio output devices by UID (hidden and `CADefaultDeviceAggregate-*` skipped), add/remove/default-change listener.
- **OutputRouting** (pure): zone's / line's override ?? global ?? system default; missing → default + warning, back on return.
- **SoundPlayer** (own serial queue): one `AVAudioEngine` per device in use, `kAudioOutputUnitProperty_CurrentDevice` set before start, one player node per sounding zone; cached decoded buffers; `PlaybackSchedule` (once / loop with a fixed 1 s gap + safety stop); `updateRouting` + reroute on device or setting change; engines stop after 30 s idle; never touches input.
- **AlarmPolicy** (pure): armed, snoozed, no stacking, one-at-a-time → play or why not.
- **SoundLibrary**: the 8 bundled `builtin:` tones only (7 from `tools/make_sounds`, plus `modern-buzzer.caf`, the owner's file) (spoken alerts and imports removed 2026-11-30; `ZoneSound.sanitized` maps any other id to the doorbell).
- **SoundController** (App, main actor): Arm/Disarm, snooze, Test/Stop, power assertion while armed.

## Library (`Sources/Library`)
- **SnapshotStore** (`ModelActor`, own SwiftData context): `Snapshots/<yyyy-MM-dd>/<uuid>.jpg` + `_crop.jpg`, index `Snapshots/index.store` (`SnapshotRecord`). `prepare` (VideoToolbox → CGImage → `SnapshotRenderer` drawing → ImageIO JPEG 0.8) runs off the actor and main actor; `add` writes files then the index; `reconcile` at launch drops entries missing either file and deletes unindexed files.
- **RetentionPolicy** (pure) + `LibrarySettings.policy`.
- **LibraryController** (App): newest-first `[SnapshotInfo]`, delete, Show in Finder (and drag out from the view), thumbnails (`CGImageSourceCreateThumbnailAtIndex` 480 px, `NSCache`), retention job.

## Settings (`Sources/Settings`)
- `AppSettings: Codable`, `settings.json`, atomic writes through one serial save queue. `rtsp.url` is saved whole with `auth=<token>`; decoding splits it into `RTSPSettings.url` (clean) + `key` (`RTSPCredentials`, `.urlKey`, never Codable itself) and `encode` joins them, so everything else sees the clean URL. An old file's `rememberLogin` is read into `legacyRememberLogin` (never written) for `CameraController.migrateRememberedKey` (`LegacyCameraKey`: read once, delete after the save).
- **Tolerant per-field decoding** (`TolerantDecoding.swift`: `c.value` / `c.optional`), unknown keys dropped; `sanitized()` clamps and drops an invalid zone. Unreadable file → kept as `settings.unreadable.json`; newer schema → `settings.v<N>.json` before defaults; older schema → `settings.v<N>.json`, then converted while decoding.

| Schema | Change |
|---|---|
| ≤ 4 | two zones, ignore masks, learned boxes, ~25 filter knobs (until 2026-11-30, tag `pre-simplify`) |
| 5 (current) | one optional `zone` (own `minScore`, `cooldownSeconds`), one optional `line` (added in Batch 2 without a version bump: tolerant decoding), `filters` = `minScore` + `secondLookScore`. Older files: `AppSettings.convertedZone` keeps the first enabled zone, the rest is dropped; non-SecuritySpy URLs reset to the default |

Fixture: `Tests/Fixtures/settings/settings_v4.json` (a real schema 4 file), tested in `SettingsMigrationTests` with an inline file shaped like the owner's.
- **Settings window** (App): `SettingsView` + `SettingsSidebar` (`SettingsPane` enum), `SettingsChrome` (`SettingsPage` card + Save bar, `SettingsForm` columns, `InfoButton`), `SettingsPanes`, `SettingsTabs` (segmented tabs; the selection lives in `AppModel.detectionTab` / `alarmTab`, remembered in UserDefaults), `DetectionSettingsView` (Zone | Line | Detector), `AlarmSettingsView` (Zone | Line | General) and the other page views. **Save model**: `SettingsDraft<Value>` (pure: base vs edited, revert, markSaved, rebase on outside changes) per page via `SettingsPages`; `SettingsSession` (in `AppModel`) owns the editors, asks Save / Don't Save / Cancel on page switch or close (`SettingsWindowCloseGuard`), sets the edited dot. The Detection page's draft holds the zone and the line without shapes and sounds (merged back by id on Save; one drawn, replaced or deleted meanwhile wins); the Alarm page's `AlarmPage` holds their sounds as `TriggerSound`s (applied through `SoundController.updateSound`), and the defaults.

## App lifecycle (`App/`)
- `NotifyMotionApp` / `AppModel` wire the controllers. Menu-bar extra (`MenuBar.swift`, always inserted). `applicationShouldTerminateAfterLastWindowClosed` → false.
- Main window (`MainView`, `MainWindowChrome`): preview + overlays (`PreviewNSView` and `BoxesNSView` stop drawing while `WindowVisibility` reports the window not on screen: `NSWindow.occlusionState`), `WindowAspectLock` (`contentAspectRatio` from the stream size), title + badges + edit toolbar.
- `PowerAssertion` (`PreventUserIdleSystemSleep`) while armed; `LoginItemController` (`SMAppService.mainApp`); `HangMonitor` (Debug, opt-in).

## Concurrency
Capture/decode on their own threads → `FrameHub` single slot (drop older) → `DetectionPipeline` actor → main-actor controllers (`@Observable`), overlays via layers. Audio on `SoundPlayer`'s queue; snapshot rendering on utility tasks.

## Logging
`os.Logger`, subsystem `com.doomlord.NotifyMotion`; categories app / capture / detect / zone / audio / library / ffmpeg. Credentials redacted at the source.
