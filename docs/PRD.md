# NotifyMotion — Product Requirements

## 1. One-liner
A small, private Mac app that watches one camera and plays a sound I choose, on the
speaker I choose, when a **person** (not a pigeon) walks into one of two areas I draw.

## 2. Camera sources (exactly one active at a time)
### 2.1 Camera through SecuritySpy (RTSP re-stream)
- **SecuritySpy only** (owner request 2026-11-30): NotifyMotion never connects to a camera directly; it watches SecuritySpy's re-stream, so the camera keeps one connection (SecuritySpy's). A URL without `cameraNum=` is refused with a pointer to SecuritySpy's URL Generator.
- Default URL pre-filled: `rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none` (SecuritySpy on this Mac, first camera).
- On app launch, a sheet asks for the **SecuritySpy URL + API key** (key field is secure; a pasted URL Generator link's `auth=<key>` moves into it). Not saved unless the sheet's **Remember the API key in the Keychain** is ticked (off by default; owner-approved 2026-11-29); then later launches connect without the sheet. Never in settings.json or logs. A direct camera URL or camera login from an older version is dropped (URL back to the default, Keychain item deleted); zones are kept.
- The key is appended to the URL in memory only (never written into a saved URL). TCP transport (more reliable than UDP over Wi-Fi). *(Phase 1: the UDP option was dropped — receiving RTP over UDP in the sandbox needs `network.server`, which we don't use.)*
- Auto-reconnect with back-off (1 s, 2 s, 5 s, 10 s, max 30 s) and a clear "Reconnecting…" banner. A rejected key stops and re-shows the sheet.
- **Detect stream** (optional): a second SecuritySpy URL for the same camera (e.g. `width=640`) set in Settings → Camera; detection runs on it, preview shows the main stream, boxes mapped between the two by normalised coords. Snapshots are taken from the main stream frame nearest in time. Without one (default), or if it fails, detection uses the main stream. *(The Hikvision `…/102` auto-probe went with direct connections.)*

### 2.2 Webcam — removed
- Webcam support (USB / AVFoundation, C922 anti-flicker) was removed on 2026-11-30 (owner request). The app watches IP cameras only, so it never needs the Camera permission.

## 3. Live preview
- Shows the live feed, scaled to fit, aspect preserved.
- Overlay: bounding box around each detected person with label and confidence, e.g. `person 87%`. Box colour = green when it is inside a zone and counts, grey when it is detected but ignored (outside zone / filtered).
- Zones drawn as semi-transparent polygons with their names.
- Toggleable **debug overlay**: shows birds and rejected boxes with the rejection reason (too small, wrong shape, too short-lived, bird overlap…), inference FPS and latency.
- Title bar (v1.1, was a status bar): camera, connection state, preview/detect FPS, armed/disarmed and status badges.

## 4. Detection zones (max 2)
- Draw as a polygon by clicking points on the preview (min 3, max ~12 points); drag points to edit; delete zone. Rectangle shortcut (drag) also fine.
- Coordinates stored normalised (0–1) so they survive resolution changes.
- Each camera has one set of zones and ignore masks. (v1.1 to 2026-11-30 the webcam had its own; those are dropped when an old settings file loads.)
- Per zone: name, colour, enabled, **sound**, volume, cooldown (default 30 s), min confidence, min object size, trigger mode (see DETECTION_AND_PIGEONS.md).
- A person "is in" a zone when the **bottom-centre of their box** (where their feet are) is inside the polygon (same rule Frigate uses). Configurable to "any overlap".
- If a person is in both zones, both zones may trigger (each has its own cooldown).

## 5. Sound
- Each zone has its own sound. Choose from bundled defaults or **import** your own (wav, aiff, mp3, m4a, caf). Imported files are **copied** into the app's container so the app never needs ongoing file access.
- **Output device** picker listing all CoreAudio output devices (built-in speakers, AirPlay, USB/Bluetooth speakers, HDMI). Default: one device for all zones; per-zone device optional (QUESTIONS.md Q6). If the chosen device disappears, fall back to system default and show a warning; switch back when it returns.
- "Test sound" button per zone.
- Playback mode per zone (all three available):
  - **Play once** (default)
  - **Repeat N times** (2–10, gap between plays 0–5 s)
  - **Loop until Stop** — big Stop button in the main window + menu-bar Stop + ⌘. ; safety auto-stop after a max duration (default 2 min, configurable).
  A new trigger while a sound is still playing on the same zone does not stack; on a different zone it plays (mixing) unless "one alarm at a time" is on.

### 5.1 Built-in alerts (generated in-repo, CC0, ~1–3 s each, 48 kHz CAF)
Soft chime · Two-tone doorbell · Triple beep · Urgent beep · Siren sweep · Bell ding · Gentle ping · Spoken "Person detected" / "Zone one" / "Zone two" (spoken ones rendered **on the user's Mac at first use** with AVSpeechSynthesizer `write(_:toBufferCallback:)` and cached in the container — Apple's system-voice licence doesn't allow shipping the rendered audio; Phase 4 decision). Generated by `tools/make_sounds/` (Swift or Python synthesis), reproducible, recorded in THIRD_PARTY_NOTICES as own work.
- Global mute / snooze (15 min, 1 h, until re-armed).

## 6. Snapshot library (no video)
- Each time a zone **plays a sound**, save one JPEG: full frame with the box and zone drawn, plus a clean crop of the person. Metadata: time, zone, confidence, box, sound played.
- Library window: grid of thumbnails, newest first, grouped by day; filter by zone and date; click to open large; delete; multi-select delete; "Show in Finder" and "Export…" (copies the selected full frames + crops into a folder picked in a panel).
- Per snapshot: **"Not a person"** button → marks false positive and feeds the false-positive suppression list (see pigeon doc).
- Retention: keep last N days (default 30) and/or max N snapshots (default 2,000); oldest deleted automatically.

## 7. App behaviour
- Single main window (v1.1: the preview only, locked to the video's aspect ratio), a Library window, Settings with a sidebar (zones and masks are drawn there).
- Arm / Disarm toggle (keyboard shortcut ⌘⇧A).
- Prevent the Mac from idle-sleeping while armed (power assertion; no permission needed). Display may sleep.
- Optional menu-bar icon showing armed state (QUESTIONS.md Q5).
- All settings persist across launches **except credentials**.

## 8. Non-functional
- Detection latency (person enters → sound) target: < 1 s on Apple silicon.
- CPU target on M1 with one 1080p stream at 5 detect fps: < 25 % of one core average for the app; use ANE/GPU.
- Works offline (LAN only). No analytics, no telemetry, no network calls except to the camera.
- Memory steady over 24 h (no leaks in frame pipeline) — tested in Phase 6.

## 9. Out of scope for v1
Multiple cameras, video recording, cloud, push to phone, face recognition, iOS app.
