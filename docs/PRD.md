# NotifyMotion — Product Requirements

## 1. One-liner
A small, private Mac app that watches one camera and plays a sound I choose, on the
speaker I choose, when a **person** (not a pigeon) walks into one of two areas I draw.

## 2. Camera sources (exactly one active at a time)
### 2.1 IP camera (RTSP)
- Default URL pre-filled: `rtsp://192.168.31.65:554/Streaming/Channels/101` (Hikvision-style main stream).
- On app launch, a sheet asks for **username + password** (password field is secure). Not saved unless the sheet's **Remember the login in the Keychain** is ticked (off by default; owner-approved 2026-11-29); then later launches connect without the sheet. Never in settings.json or logs.
- Credentials are injected into the URL in memory only (never written into a saved URL). TCP transport (more reliable than UDP over Wi-Fi). *(Phase 1: the UDP option was dropped — receiving RTP over UDP in the sandbox needs `network.server`, which we don't use.)*
- Auto-reconnect with back-off (1 s, 2 s, 5 s, 10 s, max 30 s) and a clear "Reconnecting…" banner. After 3 auth failures, stop and re-show the login sheet.
- **Sub-stream auto-probe**: after login, try `/Streaming/Channels/102` (5 s timeout). If it works, offer "Use sub-stream for detection" (default ON) — detection runs on 102, preview shows 101, boxes mapped between the two by normalised coords. Snapshots are taken from the main stream frame nearest in time. If 102 fails, use 101 for both. Manual "Detect stream URL" override in Settings.

### 2.2 Webcam (testing) — Logitech C922
- Pick any AVFoundation video device; C922 recognised by USB VID/PID.
- When a C922 (or any UVC camera exposing Power Line Frequency) is connected/selected, NotifyMotion **sets anti-flicker to 50 Hz automatically**, every time it connects (the camera forgets it on replug). Setting is visible and changeable: 50 Hz (default) / 60 Hz / Off.
- Video only — never open the microphone.

## 3. Live preview
- Shows the live feed, scaled to fit, aspect preserved.
- Overlay: bounding box around each detected person with label and confidence, e.g. `person 87%`. Box colour = green when it is inside a zone and counts, grey when it is detected but ignored (outside zone / filtered).
- Zones drawn as semi-transparent polygons with their names.
- Toggleable **debug overlay**: shows birds and rejected boxes with the rejection reason (too small, wrong shape, too short-lived, bird overlap…), inference FPS and latency.
- Title bar (v1.1, was a status bar): camera, connection state, preview/detect FPS, armed/disarmed and status badges.

## 4. Detection zones (max 2)
- Draw as a polygon by clicking points on the preview (min 3, max ~12 points); drag points to edit; delete zone. Rectangle shortcut (drag) also fine.
- Coordinates stored normalised (0–1) so they survive resolution changes.
- **Each source has its own zones and ignore masks** (v1.1): the IP camera's and the webcam's pictures are different, so shapes drawn on one never apply to the other. The webcam starts with none (it never triggers until a zone is drawn on it). Switching source in Settings → Camera swaps them; learned "Not a person" boxes are per source too.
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
