# Architecture

```
 ┌──────────────┐   CVPixelBuffer + timestamp   ┌─────────────────┐
 │ VideoSource  │ ────────────────────────────▶ │ FrameHub        │──▶ PreviewView (Metal / AVSampleBufferDisplayLayer)
 │  • RTSPSource│                               │ (latest-frame,  │
 │              │                               │  drop if busy)  │──▶ DetectionPipeline (actor)
 └──────────────┘                               └─────────────────┘         │
                                                                            ▼
                         ModelRunner (Core ML YOLOv9) → YOLOPostprocess (decode + NMS)
                                                                            │ [Detection]
                                                                            ▼
                         Tracker (IoU) → Filters (size/shape/score/bird veto/FP list/masks)
                                                                            │ [Track]
                                                                            ▼
                         ZoneEngine (point-in-polygon, persistence, cooldown) ──▶ TriggerEvent
                                                                            │
                                       ┌────────────────────────────────────┼──────────────┐
                                       ▼                                    ▼              ▼
                                SoundPlayer (device X)            SnapshotStore (JPEG)   Overlay state → UI
```

## Modules

### Capture
- `protocol VideoSource { var hub: FrameHub; func start(onState: @Sendable (SourceState) -> Void); func stop() }` — sources publish every decoded frame into the `FrameHub` they were created with; state changes (connecting / live / reconnecting / failed(reason)) come through the callback. (Phase 1 changed this from an `AsyncStream` per source so preview and detection can share one source.)
- `Frame { pixelBuffer: CVPixelBuffer (NV12 420v, IOSurface); pts: CMTime; receivedAt: ContinuousClock.Instant }`
- `FrameHub`: latest-frame slot + FPS meter; `observe {}` (synchronous, used by the preview) and `frames()` (an `AsyncStream` buffering **one** frame, for detection: a busy consumer only ever gets the newest frame). `CameraController.detectHub` is the sub-stream hub when it runs, otherwise the preview hub.
- *(Webcam support (`WebcamSource`, UVC anti-flicker over IOKit) was removed on 2026-11-30, owner request: the app watches IP cameras only.)*
- **SecuritySpy only** (2026-11-30): the app connects only to SecuritySpy re-stream URLs (`cameraNum=`, `RTSPURL.sanitizeSecuritySpy`) with the API key as `auth=`; `RTSPSource` itself stays a generic RTSP client (the capture tests also use the test server's Hikvision paths and digest login).
- **RTSPSource**: FFmpeg `libavformat` opens `rtsp://` (**TCP interleaved only**, `timeout`, video track only), reads H.264/H.265 access units (Annex-B), converts them to AVCC and feeds a **VideoToolbox** `VTDecompressionSession` (format description from SDP or in-band SPS/PPS/VPS, rebuilt when they change). Output NV12 `CVPixelBuffer`s. Runs on its own thread. Reconnect logic lives here: an interrupt callback enforces 5 s open / 5 s silence deadlines, back-off 1/2/5/10/30 s, 401 with a never-working login → login sheet at once (3 tries once a session has worked), Local Network denial detected with `NWPath.unsatisfiedReason`.
  - UDP transport is not offered: receiving RTP over UDP needs bound ports, which the sandbox allows only with `network.server` (not used).
  - FFmpeg is vendored as **LGPL, minimal**, **static** `FFmpeg.xcframework` (only rtsp/rtp/sdp demuxers, h264/hevc parsers, tcp/udp/rtp protocols; no decoders, encoders or GPL parts). Static because ad-hoc builds have no Team ID and library validation rejects embedded dylibs. Build script in `Vendor/FFmpeg/build.sh`, version pinned. FFmpeg's log lines go through a redacting callback into `os.Logger`.

### Detection
- **ModelRunner** (actor on its own serial dispatch queue, so the synchronous Core ML call never blocks a Swift-concurrency thread): loads `Resources/Models/yolov9-s.mlpackage` (compiled at build to `.mlmodelc`), `MLModelConfiguration.computeUnits = .all` (= Neural Engine; the GPU/CPU options cost 4–13× more CPU, see PROGRESS.md benchmark). Input: letterboxed 640×640 BGRA from a `CVPixelBufferPool`. **`Letterboxer`** (vImage): NV12 frames are cropped, the Y and CbCr planes scaled, then converted YCbCr→BGRA (BT.601/709 from the buffer's attachment, video/full range from the format) straight into the padded region (pad 114); BGRA input (tests) is scaled directly. Output is written into a reused IOSurface FP16 `MLMultiArray` (`outputBackings`). 640 only: the 320 conversion was benchmarked but not bundled (PROGRESS.md).
- **Region-of-interest crop**: instead of shrinking the whole 1080p frame to 640, crop to the bounding rectangle of the enabled zones (+15 % margin, + 35 % of the frame height of headroom above, because zones are on the ground and people stand up out of them; min 640 px) before letterboxing. Small distant people get more pixels → far better person-vs-pigeon separation. (Frigate does a similar "region" trick.) Phase 3: when detection runs on the 640×360 sub-stream, the crop is taken from the **newest main-stream frame** (≤ 0.5 s apart; it is decoded for the preview anyway), so the sub-stream only sets the cadence. No crop when the zones cover ≥ 90 % of the frame in both directions.
- **YOLOPostprocess**: YOLOv9 output `[1, 84, N]` (4 box + 80 class scores, no objectness). FP16 → Float with vImage, class max with `vDSP_vmax`, argmax with `vDSP_maxvi` (library code, so it's fast in -Onone Debug builds too). Best class per anchor must be `person (0)` or `bird (14)`, score ≥ 0.25 → class-wise NMS IoU 0.45 → map back from letterbox/crop to normalised frame coords. Unit-tested against fixture outputs from the Python reference (exact on the raw tensor; ≤ 2.25 px end to end).
- **Output for Phase 3**: `DetectionResult { detections: [Detection(classID, score, rect: normalised top-left CGRect, feetPoint)], frameWidth/Height, frameReceivedAt, timings }`. All person + bird boxes ≥ 0.25 are included; filtering (minScore 0.50 etc.) is Phase 3's job. `ModelRunner.detect(_:crop:)` already accepts a crop rect (frame pixels) for the ROI crop and the second-look check, and still returns full-frame normalised boxes.
- **DetectionPipeline** (actor): reads `CameraController.detectHub.frames()` (1-frame buffer), `DetectThrottle` keeps the target rate (default 5 fps, 2–15) on a steady cadence, never queues, drops frames older than 1 s; EMA stats; summary log line every 60 s. `DetectionController` (main actor) restarts it on the new hub when the sub-stream starts/stops.
- **Overlay**: Core Animation layers (`BoxesNSView`) fed directly by `DetectionController` at ≤ 10 Hz, not SwiftUI state: when every result invalidated SwiftUI views, AppKit re-laid-out the whole window, which cost more CPU than the inference. SwiftUI only shows counts (on change) and stats (1 Hz).

### Tracking, filters, zones
Detailed in `DETECTION_AND_PIGEONS.md`. All pure Swift, fully unit-tested, no UI dependencies:
`PersonFilter` (Layers 1/2/3/5, per frame) → `Tracker` (greedy IoU, median score, stationary clock) →
Layer 7 → `ZoneEngine` (feet / any-overlap, persistence, dwell, stationary, cooldown/re-arm, per zone) →
`DetectionEngine.evaluate` (second-look requests, then `TriggerEvent`s). Time comes from the frames
(`receivedAt`), so `tools/replay` runs the same code deterministically.
- **`FrameProcessor`** (owned by `DetectionPipeline`, also used by `tools/replay`): chroma check (1 Hz) → ROI crop → `ModelRunner.detect` → engine → for each verification request a second `detect` on a crop of the full-resolution frame (box + 30 %, min 160 px) → events. Triggers and second looks are logged (`zone` category); a once-a-minute line has per-reason reject counts.
- **Zones / masks / filters** live in `AppSettings` (`filters`, `falsePositives`, `zones`/`masks` (until 2026-11-30 also the webcam's `webcamZones`/`webcamMasks`, dropped when an old file loads); ≤ 2 zones, ≤ 4 masks each), tolerant per-field decoding. `AppSettings.zones`/`masks` are the live source's, so the UI, sounds and `EngineConfig` follow the source; `LearnedFalsePositive.source` keeps a box on the picture it was learned on (`activeFalsePositives`). `DetectionController` pushes an `EngineConfig` to the pipeline whenever they change, and on `CameraController.onSourceChange`.
- **UI**: `ZonesNSView` (AppKit, `draw(_:)`, redraws only on edits and while a zone flashes) shows zones/masks and hosts the editor (`PolygonEditor`, pure, unit-tested); clicks pass through unless editing, except on Settings → Zones, where a click on a zone selects its tab (`ZoneEditorModel.selectedZoneID`; the selected zone is drawn bold, the other faded). The boxes overlay colours by `PersonAnnotation` (green counts, grey ignored; reasons in debug). Events go to the main actor immediately (never throttled): flash 3 s, the zone tab's "last trigger" in Settings → Zones, the title-bar bell badge.

### Audio
- **AudioDeviceList**: CoreAudio `kAudioHardwarePropertyDevices` → devices with output streams (hidden devices and CoreAudio's private `CADefaultDeviceAggregate-*` skipped), keyed by the stable device **UID**; `AudioDeviceWatcher` listens for device add/remove and default-output changes (`AudioObjectAddPropertyListenerBlock`). Safe from any thread.
- **OutputRouting** (pure): zone override ?? global choice ?? system default; a chosen device that is missing → system default + warning; back to it when it reappears (same UID).
- **SoundPlayer**: own serial queue; one `AVAudioEngine` per output device in use, `kAudioOutputUnitProperty_CurrentDevice` set on `engine.outputNode.audioUnit` before start; one `AVAudioPlayerNode` per sounding zone (zones mix, own volume). Decoded buffers cached and preloaded. Once / repeat N with gap / loop with gap + hard safety stop (`PlaybackSchedule`). Device removed or engine configuration change → every active playback is re-resolved and restarted on the right device. Engines stop after 30 s idle. Never touches `inputNode` (no mic permission).
- **AlarmPolicy** (pure): armed? snoozed? same zone already playing (no stacking)? one-alarm-at-a-time? → play or why not.
- **SoundLibrary**: bundled tones (`tools/make_sounds`, CC0) + spoken alerts rendered on the user's Mac with `AVSpeechSynthesizer.write` at first use (cached in `Sounds/Spoken/`, never shipped) + imported copies in `Application Support/NotifyMotion/Sounds/` (validated with `AVAudioFile`, ≤ 30 s, ≤ 50 MB). Ids `builtin:…`, `spoken:…`, `imported:<uuid>`.
- **SoundController** (main actor): Arm/Disarm, snooze, Test/Stop, device list for the UI. `DetectionController.handle(_:)` calls it first for every `TriggerEvent` (unthrottled).

### Library
- **Frames**: the main-stream `FrameHub` remembers ~0.4 s of frames (`FrameRing`, ≤ 12); when a detect frame produces trigger events, `DetectionPipeline` attaches the main-stream frame **nearest in time** (the detect frame itself when detection runs on the main stream).
- **When**: `DetectionController.handle(_:)` calls `SoundController.trigger` first; only a `.play` decision calls `LibraryController.capture` (PRD §6: each time a zone *plays a sound*). Disarmed / muted / already playing → no snapshot.
- **SnapshotStore** (actor conforming to `ModelActor`, own SwiftData context): `Application Support/NotifyMotion/Snapshots/<yyyy-MM-dd>/<uuid>.jpg` (full frame with the zone polygon, the green box and a `person 87% · Zone · 14:03:22` label) + `<uuid>_crop.jpg` (clean crop, box + 25 %, ≥ 96 px), JPEG quality 0.8, no metadata; index `Snapshots/index.store` (`SnapshotRecord`: time, day, zone id/name/colour, median + second-look score, box, sound name, night, size, bytes, "not a person"). `SnapshotStore.prepare` (VideoToolbox → CGImage, Core Graphics/Core Text drawing, ImageIO) runs on a utility task off the actor and the main actor (40–50 ms at 1080p); `add` writes the files, then the index. `reconcile` at launch drops entries without files and deletes unindexed files.
- **Retention** (`RetentionPolicy`, pure): older than N days and/or beyond the newest N (Settings → Snapshots, default 30 days / 2,000, at least one limit on); runs at launch, hourly and after a save that goes over the count.
- **LibraryController** (main actor): newest-first `[SnapshotInfo]` for the UI, delete, Export… (folder panel, `files.user-selected.read-write`), Show in Finder, "Not a person" → `AppSettings.falsePositives` (with the snapshot id and zone) → engine config. Thumbnails: `CGImageSourceCreateThumbnailAtIndex` (480 px) off the main actor, `NSCache`.
- **Library window** (⌘L): `LazyVGrid` with pinned day headers, zone/date filters, inspector, large view (sheet, ←/→), keyboard selection; Settings → Snapshots: retention + the learned boxes list.

### Settings
- `AppSettings: Codable` with `schemaVersion`; stored at `Application Support/NotifyMotion/settings.json`; atomic writes; migration function per version. Credentials are **not** a field of this type (only the `rtsp.rememberLogin` / `tapo.rememberPassword` switches; remembered passwords live in the Keychain, `PasswordStore`).
- Decoding is tolerant per field (missing or bad values take defaults, unknown keys are dropped), so adding a field needs no migration step; `SettingsStore.migrate` has a step only when a value's meaning changes. **Schema 1** = Phases 0–5, **schema 2** = v1.0: `onboardingCompleted` (a schema-1 file means an existing user → `true`; no file → `false`, the guide shows). **Schema 3** = Sensitivity presets: a file whose preset knobs equal the old defaults (Strict) moves to Balanced, a hand-tuned one is kept. **Schema 4** (current) = zones per source: an older file saved while the webcam was live moves its zones, masks and learned boxes to the webcam. An unreadable file is copied to `settings.unreadable.json` and a file from a newer version to `settings.v<N>.json` before anything is saved over it. `Tests/Fixtures/settings/settings_phase1…5.json` (schema 1) and `settings_v2…v4.json` (written by the app's encoder at the last commit of each schema) are migrated in `SettingsMigrationTests`. `AppSettings.init(from:)` only decodes; every version step lives in `SettingsStore.migrate`.

### App lifecycle (Phase 6)
- **Menu-bar extra** (`MenuBarExtra`, always inserted, Q5): shield (armed / disarmed / muted) or bell (playing); status lines, Stop, Arm/Disarm, Mute, Open window, Library, Settings, Quit.
- **Keeps running**: `AppDelegate.applicationShouldTerminateAfterLastWindowClosed` → false; capture, detection and sounds don't depend on the window; Dock click or the menu reopens it.
- **Power**: `PowerAssertion` (`PreventUserIdleSystemSleep`) held by `SoundController` while armed.
- **Start at login**: `LoginItemController` wraps `SMAppService.mainApp` (Settings → General). At launch the SecuritySpy sheet (URL + API key) appears unless the key was remembered in the Keychain (login sheet "Remember", off by default).
- **Windows (v1.1)**: the main window is only the preview (`MainView`); `WindowAspectLock` sets `contentAspectRatio` to the stream's size (content kept below the title bar, so the picture has no bars) and the title/badges replace the status bar (`MainWindowChrome.swift`). Settings is a `NavigationSplitView` with one page per `SettingsPane`; Zones and Ignore Masks have no picture of their own: Add / Edit Shape call `ZoneEditorModel.begin` and bring the main window forward, where shapes are drawn on its big picture (`ZonesOverlay`). While editing, the main window's title and toolbar show the edit (`ZoneEditButtons`, hint) and the page shows it with Cancel / Done; when it ends the main window reopens Settings. While one of those pages is on screen (`ShapesPageMarker`: window occlusion + close → `ZoneEditorModel.settingsPage`), the main window draws the selected zone bold (a click on a zone selects its tab) or the masks stronger.
- **Getting started** (`OnboardingSteps` + `GettingStartedSection`): 3 non-modal steps on the Settings → Getting Started page (opened at launch while unfinished), each ticked by real state (camera live, ≥ 1 zone, armed); first run doesn't show the login sheet by itself.
- **Steady state**: `SteadyStateTests` counts heap allocations per frame through libmalloc's `malloc_logger` hook (pools/reused backings: no frame-sized allocations except vImageScale's internal shear buffers) and checks the footprint stays flat.

### Concurrency
- `DetectionPipeline` is an `actor`. Capture threads hand frames over via a single-slot "latest frame" box (drop older). UI observes `@Observable` view models on `@MainActor`, updated at ≤ 10 Hz.

### Logging
- `os.Logger` with subsystem `com.doomlord.NotifyMotion`; categories app/capture/detect/zone/audio/library/hub, plus `ffmpeg` (FFmpeg's own log lines). Credentials redacted. **Help → Export Diagnostics…** (Phase 6): settings + this run's log lines from the last hour (`OSLogStore(scope: .currentProcessIdentifier)`), redacted again, saved where the user picks.
