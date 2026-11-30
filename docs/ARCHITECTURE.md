# Architecture

```
 SecuritySpy RTSP ──▶ RTSPSource ──▶ FrameHub (main) ──────────────▶ PreviewView (AVSampleBufferDisplayLayer)
   (main + optional        │          (latest frame, 0.4 s ring)
    detect URL)            └────▶ FrameHub (detect, if a detect URL) ─┐ (else the main hub)
                                                                     ▼
          DetectionPipeline (actor, throttled, never queues) → FrameProcessor:
            night check → ROI crop (main frame) → ModelRunner (Core ML) → YOLOPostprocess
            → DetectionEngine: PersonFilter → Tracker → learned FPs → ZoneEngine → second look → [TriggerEvent]
                                                                     ▼
          DetectionController (main actor) ── overlay layers (≤ 10 Hz)
              └─ for each event: SoundController.trigger ──▶ SoundPlayer (device X) + TapoController (hub siren)
                                     └─ if it plays: LibraryController.capture ──▶ SnapshotStore (JPEG + SwiftData)
```

## Capture (`Sources/Capture`)
- `VideoSource { hub; start(onState:); stop() }`: sources publish decoded frames into the `FrameHub` they were created with; state (connecting / live / reconnecting / failed(reason)) via callback.
- `Frame { pixelBuffer (NV12 420v, IOSurface), pts, receivedAt }` — all timing uses `receivedAt`.
- `FrameHub`: latest-frame slot + fps meter; `observe {}` (synchronous, preview) and `frames()` (1-frame-buffer `AsyncStream`, detection); optional `FrameRing` (~0.4 s) on the main hub for snapshots.
- **RTSPSource**: generic RTSP client. FFmpeg `libavformat` (TCP interleaved, video track only) → Annex-B access units → AVCC → `VideoDecoder` (VideoToolbox, format description from SDP or in-band SPS/PPS/VPS, rebuilt on change). Own thread; interrupt callback enforces 5 s open / 5 s silence; back-off 1/2/5/10/30 s; auth failure on a never-working key → login sheet at once; Local Network denial via `NWPath.unsatisfiedReason`. FFmpeg log lines go through a redacting callback.
- **RTSPURL**: SecuritySpy rules (`sanitizeSecuritySpy`: `cameraNum=` required, `auth=` key extracted, `user:pass@` dropped), credential injection in memory, redaction (`redacted(url, credentials)`, compiled regex), back-off table.
- **CameraController** (App, main actor): owns sources/hubs, login sheet flow, detect-stream start/stop (`detectHub` = detect hub or main hub), Debug test URL (session only).

## Detection (`Sources/Detection`)
- **ModelRunner**: actor on its own serial dispatch queue; loads the bundled `yolov9-s.mlpackage` (`.all` compute units); `detect(_:crop:)` returns full-frame normalised boxes; postprocessor built from the label count; output written into a reused FP16 IOSurface `MLMultiArray`.
- **Letterboxer** (vImage): crop + scale NV12 planes, YCbCr→BGRA (601/709 from attachments) into a padded 640×640 pool buffer.
- **YOLOPostprocess**: `[1, 84, N]`, vImage/vDSP for FP16→Float, max, argmax; best class must be person (0) or bird (14), ≥ 0.25 → class-wise NMS 0.45 → map back from letterbox/crop. Matches the Python fixtures.
- **Regions**: ROI crop (enabled zones' bounds + 15 % margin + 35 % frame-height headroom, min 640 px, none when zones cover ≥ 90 %), second-look crop (box + 30 %, min 160 px), `ChromaMeter`/`NightDetector`.
- **PersonFilter → Tracker → ZoneEngine → DetectionEngine.evaluate**: pure Swift, unit-tested, details in DETECTION_AND_PIGEONS.md. Time comes from frames, so `tools/replay` is deterministic.
- **FrameProcessor** (shared with `tools/replay`): night check (1 Hz) → ROI → detect → engine → second-look detects → events; logs triggers and once-a-minute reject counts.
- **DetectionPipeline** (actor): reads `detectHub.frames()`, `DetectThrottle` (2–15 fps, default 5, steady cadence, drops frames > 1 s old), attaches the main-stream frame nearest in time to events, EMA stats.
- **DetectionController** (App, main actor): pushes `EngineConfig` when settings change, feeds the overlay (`BoxesNSView`, Core Animation) directly, sends events to the main actor unthrottled (flash, last trigger, sound, snapshot), Calibrate size.

## Zones (`Sources/Zones`) and editing UI
- `Zone`, `IgnoreMask` (normalised polygons, `Geometry.isValidPolygon`), `Geometry` (area, point-in-polygon, IoU, simplicity), `PolygonEditor` (pure editing state machine), `ZoneEngine` (feet / any-overlap, persistence, dwell, stationary, cooldown/re-arm per zone).
- `ZonesNSView` (App, AppKit `draw(_:)`) on the main window shows zones/masks and hosts the editor; clicks pass through unless editing (or selecting a zone while Settings shows Zones). `ZoneEditorModel` is shared by the Settings pages and the main window (`begin`, `selectedZoneID`, `settingsPage` from `ShapesPageMarker`).

## Audio (`Sources/Audio`)
- **AudioDeviceList** / `AudioDeviceWatcher`: CoreAudio output devices by UID (hidden and `CADefaultDeviceAggregate-*` skipped), add/remove/default-change listener.
- **OutputRouting** (pure): zone override ?? global ?? system default; missing → default + warning, back on return.
- **SoundPlayer** (own serial queue): one `AVAudioEngine` per device in use, `kAudioOutputUnitProperty_CurrentDevice` set before start, one player node per sounding zone; cached decoded buffers; `PlaybackSchedule` (once / repeat / loop + safety stop); `updateRouting` + reroute on device or setting change; engines stop after 30 s idle; never touches input.
- **AlarmPolicy** (pure): armed, snoozed, no stacking, one-at-a-time → play or why not.
- **SoundLibrary**: `builtin:` tones, `spoken:` alerts (rendered with `AVSpeechSynthesizer.write` at first use into `Sounds/Spoken/`), `imported:<uuid>` copies (validated, ≤ 30 s / 50 MB).
- **SoundController** (App, main actor): Arm/Disarm, snooze, Test/Stop, power assertion while armed, rings the hub via `TapoController`.
- **Tapo**: `TapoProtocol` (pure SSL-AES port of python-kasa: two-step handshake, SHA-256/MD5 hash detection, AES-128-CBC, `Tapo_tag`/`Seq`, `multipleRequest`, deterministic `JSONValue`), `TapoHubClient` (actor, ephemeral URLSession, self-signed cert accepted for the hub's address only, email then `admin` as username, one re-login on session errors), `TapoController` (App: connect, ring, stop, test, forget, Keychain read off the main actor). `TapoSettings` owns host/volume/duration rules.

## Library (`Sources/Library`)
- **SnapshotStore** (`ModelActor`, own SwiftData context): `Snapshots/<yyyy-MM-dd>/<uuid>.jpg` + `_crop.jpg`, index `Snapshots/index.store` (`SnapshotRecord`). `prepare` (VideoToolbox → CGImage → `SnapshotRenderer` drawing → ImageIO JPEG 0.8) runs off the actor and main actor; `add` writes files then the index; `reconcile` at launch drops entries missing either file and deletes unindexed files.
- **RetentionPolicy** (pure) + `LibrarySettings.policy`.
- **LibraryController** (App): newest-first `[SnapshotInfo]`, delete, Export… (folder panel), Show in Finder, Not a person → `AppSettings.falsePositives`, thumbnails (`CGImageSourceCreateThumbnailAtIndex` 480 px, `NSCache`), retention job.

## Settings (`Sources/Settings`)
- `AppSettings: Codable`, `settings.json`, atomic writes through one serial save queue. No credential fields (only `rtsp.rememberLogin`, `tapo.rememberPassword`).
- **Tolerant per-field decoding** (`TolerantDecoding.swift`: `c.value` / `c.optional`), unknown keys dropped; `init(from:)` only decodes, `sanitized()` clamps, `SettingsStore.migrate` holds every version step. Unreadable file → kept as `settings.unreadable.json`; newer schema → `settings.v<N>.json` before defaults.

| Schema | Change |
|---|---|
| 1 | Phases 0–5 |
| 2 | `onboardingCompleted` (existing users → true) |
| 3 | Sensitivity presets: untouched old defaults → Balanced, hand-tuned kept |
| 4 (current) | per-source zones. The webcam has since been removed (no schema bump): its keys, shapes and learned boxes are dropped on load, and `sanitized()` resets non-SecuritySpy URLs to the default |

Fixtures: `Tests/Fixtures/settings/` (phase1–5, v2–v4), tested in `SettingsMigrationTests` / `WebcamRemovalTests`.
- **Settings window** (App): `SettingsView` + `SettingsSidebar` (`SettingsPane` enum), `SettingsChrome` (`SettingsPage` card + Save bar, `SettingsForm` columns, `InfoButton`), `SettingsPanes` / per-page views. **Save model**: `SettingsDraft<Value>` (pure: base vs edited, revert, markSaved, rebase on outside changes) per page via `SettingsPages`; `SettingsSession` (in `AppModel`) owns the editors, asks Save / Don't Save / Cancel on page switch or close (`SettingsWindowCloseGuard`), sets the edited dot. Shapes are merged back by id on Save; zone sounds go through `SoundController.updateSound`.

## App lifecycle (`App/`)
- `NotifyMotionApp` / `AppModel` wire the controllers. Menu-bar extra (`MenuBar.swift`, always inserted). `applicationShouldTerminateAfterLastWindowClosed` → false.
- Main window (`MainView`, `MainWindowChrome`): preview + overlays, `WindowAspectLock` (`contentAspectRatio` from the stream size), title + badges + edit toolbar.
- `PowerAssertion` (`PreventUserIdleSystemSleep`) while armed; `LoginItemController` (`SMAppService.mainApp`); `Onboarding` (Getting Started); `Diagnostics` (Export Diagnostics); `HangMonitor` (Debug, opt-in).

## Concurrency
Capture/decode on their own threads → `FrameHub` single slot (drop older) → `DetectionPipeline` actor → main-actor controllers (`@Observable`), overlays via layers. Audio on `SoundPlayer`'s queue; Tapo commands serialised off the main thread; snapshot rendering on utility tasks.

## Logging
`os.Logger`, subsystem `com.doomlord.NotifyMotion`; categories app / capture / detect / zone / audio / library / hub / ffmpeg. Credentials redacted at the source and again in Export Diagnostics (`OSLogStore(scope: .currentProcessIdentifier)`, last hour).
