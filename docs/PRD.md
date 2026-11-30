# NotifyMotion — what the app does (current behaviour)

The reference for polish and refactoring: changes must keep this behaviour unless the owner asks.
Section numbers are cited in code comments (`PRD §N`) — keep them stable.

## 1. One-liner
A small, private Mac app that watches one camera through SecuritySpy and plays a sound I choose, on the
speaker I choose, when a **person** (not a pigeon) walks into the area I
draw.

## 2. Camera
### 2.1 SecuritySpy re-stream (the only source)
- Only SecuritySpy RTSP URLs (`cameraNum=` required; otherwise refused with a pointer to SecuritySpy's URL Generator). Default: `rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none`.
- **Saved URL, token included** (2026-11-30): settings.json keeps the whole URL Generator link, `auth=<token>` (a resource token scoped to this stream, or an API key). A launch with a token connects at once; the **login sheet** (one URL field) appears only when there is no token yet or SecuritySpy rejects it (401). The UI shows the URL with `auth=***`; typed back unchanged (or without `auth=`) it keeps the saved token, a pasted one replaces it. Logs, About and error text never show the token.
- Older settings: a key that "Remember the API key in the Keychain" saved is moved into settings.json once at the first launch (the Keychain item is deleted; one redacted log line); without one, the login sheet asks.
- TCP only. Auto-reconnect 1, 2, 5, 10, then 30 s with a "Reconnecting…" banner. A rejected token stops and re-shows the sheet. Local Network denial → message + button to System Settings.
- **One stream**: preview, detection (always the whole frame), second look and snapshots all use the one URL (Settings → Camera → Stream URL). No separate detect stream (removed 2026-11-30; an old file's `detectStreamURL` is ignored). Tip: ~10–15 fps on the camera / in SecuritySpy is enough (detection needs 5) and halves decoding.
- **Camera name** (optional, ≤ 40 chars): shown in the window title, menu bar and "Connecting to …" instead of the address.
- Old settings with a direct-camera URL fall back to the default URL; the zone and sounds are kept.

## 3. Main window (live preview)
- The picture only, resizable, locked to the video's aspect ratio (no bars; 16:9 before the first frame).
- The picture and the boxes stop drawing while the window is closed, minimised or fully covered; detection, sounds and snapshots keep running.
- Title: camera name/address + preview/detect fps, or the connection state. Title-bar badges: last trigger (opens Library), Armed (click toggles), sound playing (click stops), speaker missing, snooze, model failure, Snapshot Library button, ⓘ details popover, ⚙ Settings.
- Overlay: box per person with `Human 87%`; green = counts (in the zone by its rule, or crossing the line this frame), grey = ignored. The zone as a semi-transparent orange polygon; the line in blue with a direction arrow and "A" / "B" on its two sides (no names on the preview). Each flashes 3 s when it triggers. While one is in cooldown the title bar shows an hourglass badge in its colour, **Zone 24 s** / **Line 8 s**, counting down until it can fire again (the zone's ends early once it has been empty for its re-arm time).
- **Debug overlay** (toggle): birds, low-score and rejected boxes with the reason, inference fps/latency.
- Right-click menu: Arm, Stop Sound, Zone and Line…, Camera…, Settings…, Snapshot Library, Debug Overlay.
- Big Stop button over the picture while a sound plays.

## 4. Zone and line
- **One zone** (or none), normalised coordinates, always orange. No ignore masks.
- Drawn **on the main window**, started from Settings → Detection (Draw Zone… / Edit Shape): click points (≥ 3, ≤ 12), click the first point or Return to finish; drag on an empty picture = rectangle; drag points, click an edge to add a point, Delete removes, Esc cancels. While editing, the main window's title/toolbar show the hint and Undo / Cancel / Done; finishing returns to Settings. Shapes that would be invalid (flat/tiny/self-crossing) can't be finished. Delete Zone removes it at once.
- The zone's settings: name, on/off, sound (§5), min confidence (the global one unless set: "custom" badge, **Use Default**), cooldown (default 30 s), last trigger.
- A person is in the zone by the zone's **Counts when** rule (Settings → Detection → Zone): **Feet inside** (default) = the **bottom-centre of the box** is inside; **Legs inside** = the lower 40 % of the box overlaps the zone; **Any overlap** = any part of the box overlaps it. The box must also score at least the zone's confidence (default 50 %). Before it fires, the person is checked again on a crop of the full-resolution picture (**second look**): it must score at least 60 % and beat every other kind of object overlapping it. A failed check is retried after 3 s while someone is still inside.
- After a trigger the zone is quiet for its cooldown, or until it has been empty for its **Re-arm when empty** time (Settings → Detection → Zone, default 5 s, 0–60 s; Off = the whole cooldown always runs).
- **One crossing line** (or none), normalised, always blue. Drawn on the main window from Settings → Detection (Draw Line… / Edit Line): click one end, then the other (or drag from one end to the other); drag either end to move it; Return or Done saves, Esc cancels, Undo Point removes the last end. Lines shorter than 2 % of the picture can't be finished. Delete Line removes it at once.
- Sides: **A** is on the left of the line as drawn from its first end to its second (a line drawn left to right has A above, B below). The line's settings: name, on/off, **direction Both ways / A → B / B → A**, sound (§5), min confidence (global unless set), cooldown (default **10 s**), last trigger.
- The line fires when a tracked person's feet move from one side to the other across the segment (passing exactly through an end counts, passing beside it doesn't), in a direction the line wants, and the second look passes. A failed second look doesn't fire (the moment has passed); that person's crossings aren't re-checked for 3 s. Each person fires at most once per direction; after a trigger the line is quiet for its cooldown, which also covers someone jittering on the line. A person lost for more than 1.5 s starts afresh.
- Settings files from before 2026-11-30 (two zones, masks, many rules): the first enabled zone is kept with its name, shape, sound, confidence and cooldown; the rest is dropped. A copy of the old file is kept as `settings.v<N>.json`.

## 5. Sound
- Per zone and per line (Settings → Alarm → Zone / Line tabs): sound (8 built-in tones: 7 synthesised + the owner's "Modern buzzer"), volume, output device override, playback **Play once / Loop until Stop** (fixed 1 s gap), Test. Older settings with a spoken alert or an imported sound fall back to the doorbell; "repeat N" becomes Play once.
- Global (Alarm → General): default output (CoreAudio devices; missing device → system default + warning, back when it returns), loop safety stop (default 2 min), one alarm at a time.
- Same zone (or line) already playing → no stacking; the other one mixes unless one-alarm-at-a-time.
- Stop: Stop button, menu-bar bell, ⌘. ; Disarm and Mute also stop. Changing a zone's, the line's or the global output moves a playing alarm.
- **Arm / Disarm** (⌘⇧A, title badge, menu bar, Settings → Alarm → General). Disarmed: detection, overlay and zone flashes continue, no sound, no snapshot. **Mute** 15 min / 1 h / until re-armed (not saved across launches).

- **Also trigger SecuritySpy recording** (Alarm → General, off by default): when a trigger plays its sound (same moment as the snapshot), NotifyMotion sends SecuritySpy one `++triggermd?cameraNum=<n>&auth=<token>` (HTTP GET, same host, port, camera and token as the stream; 3 s timeout, never retried, no redirects followed). SecuritySpy treats it as motion and records if that camera's Motion Capture is armed. The token's SecuritySpy account needs permission to trigger motion detection (else HTTP 401, logged). Failures are logged with `auth=***`; the sound plays either way. Not sent while a Debug clip plays.
- Alerts are Mac audio outputs only (built-in, USB, Bluetooth, AirPlay…). Settings from the Tapo-hub era load fine: the `tapo` block is dropped and the app no longer touches the Keychain.

## 6. Snapshot library (no video)
- Each time the zone or the line **plays a sound**: full frame (the zone, or the line with its arrow, + green box + `Human 87% · Zone · time` label, `· Line A→B ·` for a crossing) and a clean crop of the person, from the detected frame itself. Metadata: time, zone, scores, box, sound.
- Library window (⌘L): thumbnails grouped by day, newest first; filter by trigger (zone or line) and date; inspector; large view (←/→); delete / multi-delete; Show in Finder; drag out (no Export: it needed the file entitlement).
- Retention: 30 days and/or 2,000 snapshots by default (at least one limit on), at launch, hourly and after saves.

## 7. App behaviour
- **Settings window**: sidebar (General, Camera, Detection, Alarm, Snapshots), card pages with "Label:" columns and ⓘ popovers. **Detection** has tabs **Zone | Line | Detector**, **Alarm** has **Zone | Line | General** (a segmented control at the top; a dot on a tab with unsaved edits; the last tab is remembered; Draw Zone… / Draw Line… and returning from the main-window editor show the matching Detection tab). Each page edits one draft for all its tabs: **Save (⌘S) / Revert**, a dot on pages with unsaved changes, Save / Don't Save / Cancel when leaving a page or closing the window. Actions (the shape and the line, Delete Zone / Line, Arm, Stop, Connect, Forget) apply at once.
- **Detection page**: Zone and Line tabs (§4; the sound is a link to the Alarm page), Detector tab: min confidence (default 50 %), second look (default 60 %), detect rate (2–15 fps, default 5), debug overlay, live counts, model facts.
- **Alarm page**: Zone and Line tabs (§5), General tab: Arm / Mute / Stop, default output, loop safety stop, one alarm at a time, also trigger SecuritySpy recording.
- **First run**: the login sheet asks for the SecuritySpy URL (with its `auth=` token) at once (no Getting Started guide since 2026-11-30); the zone and the line are drawn from Settings → Detection.
- **Menu-bar shield** always present (armed / disarmed / muted / bell while playing): status, camera line, Stop, Arm/Disarm, Mute, Open, Library, Settings, Quit. Closing the window keeps the app running.
- Mac doesn't idle-sleep while armed (power assertion; display may sleep). **Start at login** (Settings → General, off by default).
- Help → the README. No Export Diagnostics (it needed a save panel and the file entitlement): `log show` covers it.
- Everything persists across launches (the SecuritySpy token too, inside the URL) except mute.

## 8. Non-functional
- Person enters → sound: < 1 s (measured: sound 8–75 ms after the trigger).
- ~10–11 % of one core on the M4 with the window open, ~9 % closed (1080p at 15 fps, detect at 5 fps, Debug build); inference on the Neural Engine. Preview drawing pauses while the window is hidden.
- LAN only, no telemetry; memory flat over long runs.

## 9. Not doing
Multiple cameras, video recording, cloud, push to phone, webcams, direct camera connections, iOS app.
