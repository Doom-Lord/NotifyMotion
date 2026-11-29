# Architecture

```
 ┌──────────────┐   CVPixelBuffer + timestamp   ┌─────────────────┐
 │ VideoSource  │ ────────────────────────────▶ │ FrameHub        │──▶ PreviewView (Metal / AVSampleBufferDisplayLayer)
 │  • RTSPSource│                               │ (latest-frame,  │
 │  • Webcam    │                               │  drop if busy)  │──▶ DetectionPipeline (actor)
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
- **RTSPSource**: FFmpeg `libavformat` opens `rtsp://` (**TCP interleaved only**, `timeout`, video track only), reads H.264/H.265 access units (Annex-B), converts them to AVCC and feeds a **VideoToolbox** `VTDecompressionSession` (format description from SDP or in-band SPS/PPS/VPS, rebuilt when they change). Output NV12 `CVPixelBuffer`s. Runs on its own thread. Reconnect logic lives here: an interrupt callback enforces 5 s open / 5 s silence deadlines, back-off 1/2/5/10/30 s, 401 with a never-working login → login sheet at once (3 tries once a session has worked), Local Network denial detected with `NWPath.unsatisfiedReason`.
  - UDP transport is not offered: receiving RTP over UDP needs bound ports, which the sandbox allows only with `network.server` (not used).
  - FFmpeg is vendored as **LGPL, minimal**, **static** `FFmpeg.xcframework` (only rtsp/rtp/sdp demuxers, h264/hevc parsers, tcp/udp/rtp protocols; no decoders, encoders or GPL parts). Static because ad-hoc builds have no Team ID and library validation rejects embedded dylibs. Build script in `Vendor/FFmpeg/build.sh`, version pinned. FFmpeg's log lines go through a redacting callback into `os.Logger`.
  - Alternative if FFmpeg build becomes a time sink: VLCKit (LGPL). Ask before switching.
- **WebcamSource**: `AVCaptureSession`, video-only input, `AVCaptureVideoDataOutput` (420v), `alwaysDiscardsLateVideoFrames = true`. Preset 1280×720 for C922. Unplug/replug and runtime errors restart the session.
- **UVCControl** (IOKit): find the USB device matching the AVCaptureDevice (`uniqueID` contains locationID + VID/PID), walk the configuration descriptor to find the VideoControl interface number and the **Processing Unit** ID (CS_INTERFACE, subtype `VC_PROCESSING_UNIT` = 0x05), then send `SET_CUR` (bmRequestType 0x21, bRequest 0x01, wValue `0x05 << 8` = `PU_POWER_LINE_FREQUENCY_CONTROL`, wIndex `(unitID << 8) | vcInterface`, 1 byte: 0 off / 1 = 50 Hz / 2 = 60 Hz) via `DeviceRequest` on the device's default control pipe. Read back with `GET_CUR` (0x81) to verify. Re-apply on every (re)connect and after `AVCaptureSession` starts (some cameras reset on stream start).
  - C922: VID `0x046D`, PID `0x085C` (verify on device via `system_profiler SPUSBDataType`; don't hard-code the unit ID — parse it). Verified in Phase 1: VideoControl interface 0, Processing Unit 3, bmControls `5B 17`; `DeviceRequestTO` works **without** opening the device, so the system UVC driver keeps streaming. Real descriptor in `Tests/Fixtures/c922_config_descriptor.bin`.

### Detection
- **ModelRunner**: loads `Resources/Models/yolov9-s.mlpackage` (compiled at build to `.mlmodelc`), `MLModelConfiguration.computeUnits = .all`. Input: letterboxed square image (default 640, configurable 320/640) — preprocessing via `vImage`/Core Image, reuse buffers (pool) to avoid allocations.
- **Region-of-interest crop**: instead of shrinking the whole 1080p frame to 640, crop to the bounding rectangle of the enabled zones (+15 % margin, min 640 px) before letterboxing. Small distant people get more pixels → far better person-vs-pigeon separation. (Frigate does a similar "region" trick.)
- **YOLOPostprocess**: YOLOv9 output `[1, 84, N]` (4 box + 80 class scores, no objectness). Keep classes `person (0)` and `bird (14)`. Confidence pre-filter 0.25 → class-wise NMS IoU 0.45 → map back from letterbox/crop to normalised frame coords. Unit-tested against fixture outputs from the Python reference.
- **Detect FPS**: default 5 fps (configurable 2–15). Drop frames when busy; never queue.

### Tracking, filters, zones
Detailed in `DETECTION_AND_PIGEONS.md`. All pure Swift, fully unit-tested, no UI dependencies.

### Audio
- **AudioDeviceList**: CoreAudio `kAudioHardwarePropertyDevices` → filter devices with output streams; listen for device add/remove (`AudioObjectAddPropertyListenerBlock`).
- **SoundPlayer**: one `AVAudioEngine` per output device in use; set `kAudioOutputUnitProperty_CurrentDevice` on `engine.outputNode.audioUnit` before start. Preload buffers. Never touches input (no mic permission).
- **SoundLibrary**: bundled sounds + imported copies in `Application Support/NotifyMotion/Sounds/`.

### Library
- `Application Support/NotifyMotion/Snapshots/YYYY-MM-DD/<uuid>.jpg` (+ `_crop.jpg`) and an index (SwiftData model `Snapshot`). Thumbnails generated with `CGImageSourceCreateThumbnailAtIndex`, cached.
- Retention job runs on launch and hourly.

### Settings
- `AppSettings: Codable` with `schemaVersion`; stored at `Application Support/NotifyMotion/settings.json`; atomic writes; migration function per version. Credentials are **not** a field of this type.

### Concurrency
- `DetectionPipeline` is an `actor`. Capture threads hand frames over via a single-slot "latest frame" box (drop older). UI observes `@Observable` view models on `@MainActor`, updated at ≤ 10 Hz.

### Logging
- `os.Logger` with subsystem `com.<you>.NotifyMotion`; categories capture/detect/zone/audio/library. Credentials redacted. Optional "Export diagnostics" (last 1 h of logs + settings without secrets) in Phase 6.
