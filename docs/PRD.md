# NotifyMotion — what the app does (current behaviour)

The reference for polish and refactoring: changes must keep this behaviour unless the owner asks.
Section numbers are cited in code comments (`PRD §N`) — keep them stable.

## 1. One-liner
A small, private Mac app that watches one camera through SecuritySpy and plays a sound I choose, on the
speaker I choose (and optionally a Tapo hub siren), when a **person** (not a pigeon) walks into one of
two areas I draw.

## 2. Camera
### 2.1 SecuritySpy re-stream (the only source)
- Only SecuritySpy RTSP URLs (`cameraNum=` required; otherwise refused with a pointer to SecuritySpy's URL Generator). Default: `rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none`.
- Login sheet at launch: **URL + API key** (secure field; a pasted URL Generator link's `auth=<key>` moves into it). "Remember the API key in the Keychain" (off by default) → later launches connect without the sheet. The key is appended in memory only, never saved in a URL or settings.json.
- TCP only. Auto-reconnect 1, 2, 5, 10, then 30 s with a "Reconnecting…" banner. A rejected key stops and re-shows the sheet. Local Network denial → message + button to System Settings.
- **Detect stream** (optional): a second SecuritySpy URL for the same camera (Settings → Camera); detection runs on it, preview shows the main stream, boxes mapped by normalised coords. Empty (default) or failing → detection uses the main stream.
- **Camera name** (optional, ≤ 40 chars): shown in the window title, menu bar and "Connecting to …" instead of the address.
- Old settings with a direct-camera URL fall back to the default URL; zones, masks and sounds are kept.

## 3. Main window (live preview)
- The picture only, resizable, locked to the video's aspect ratio (no bars; 16:9 before the first frame).
- Title: camera name/address + preview/detect fps, or the connection state. Title-bar badges: last trigger (opens Library), Armed (click toggles), sound playing (click stops), speaker missing, snooze, night, model failure, Snapshot Library button, ⓘ details popover, ⚙ Settings.
- Overlay: box per person with `person 87%`; green = in a zone and counts, grey = ignored. Zones as semi-transparent polygons with names; a zone flashes 3 s when it triggers.
- **Debug overlay** (toggle): birds, low-score and rejected boxes with the reason, inference fps/latency.
- Right-click menu: Arm, Stop Sound, Zones…, Ignore Masks…, Camera…, Settings…, Snapshot Library, Debug Overlay.
- Big Stop button over the picture while a sound plays.

## 4. Zones and ignore masks
- Max **2 zones**, max **4 ignore masks**, normalised coordinates, one set per camera.
- Drawn **on the main window**, started from Settings → Zones / Ignore Masks (Add… / Edit Shape): click points (≥ 3), click the first point or Return to finish; drag on an empty picture = rectangle; drag points, click an edge to add a point, Delete removes, Esc cancels. While editing, the main window's title/toolbar show the hint and Undo / Cancel / Done; finishing returns to Settings. Shapes that would be invalid (flat/tiny/self-crossing) can't be finished.
- While Settings shows Zones, the main window draws the selected zone bold and a click on a zone selects its tab; on Ignore Masks the masks are drawn stronger.
- Per zone: name, colour, enabled, sound settings (§5), rules (confidence, size, persistence, cooldown, trigger mode — each optional, "custom" badge, **Use Defaults**), last trigger, Calibrate size (stand in the zone 5 s → suggested min height).
- A person is in a zone when the **bottom-centre of the box** is inside (or "any overlap", per zone). Both zones can trigger independently.

## 5. Sound
- Per zone: sound (7 built-in tones, 3 spoken alerts rendered on the Mac at first use, or an imported file — wav/aiff/mp3/m4a/caf, ≤ 30 s, copied into the container), volume, output device override, playback **once / repeat N (2–10, gap 0–5 s) / loop until Stop**, "Ring the Tapo hub" switch, Test.
- Global: default output (CoreAudio devices; missing device → system default + warning, back when it returns), loop safety stop (default 2 min), one alarm at a time.
- Same zone already playing → no stacking; another zone mixes unless one-alarm-at-a-time.
- Stop: Stop button, menu-bar bell, ⌘. ; Disarm and Mute also stop. Changing a zone's or the global output moves a playing alarm.
- **Arm / Disarm** (⌘⇧A, title badge, menu bar, Settings → Sounds). Disarmed: detection, overlay and zone flashes continue, no sound, no snapshot. **Mute** 15 min / 1 h / until re-armed (not saved across launches).

### 5.1 Tapo hub siren (optional)
- Settings → Tapo Hub: hub IP[:port], Tapo account email + password, "Remember the password in the Keychain" (on by default), Connect (status shows model/name), siren sound from the hub's list, volume 1–10, duration 5–300 s, Test Hub Alarm (5 s), Forget Hub.
- When a zone's sound plays (armed, not muted, policy says play) and the zone's "Ring the Tapo hub" is on (default), the hub rings too; Stop / Disarm / Mute stop it. H200 only, direct LAN HTTPS, no cloud.

## 6. Snapshot library (no video)
- Each time a zone **plays a sound**: full frame (zone + green box + `person 87% · Zone · time` label) and a clean crop of the person, from the main-stream frame nearest in time. Metadata: time, zone, scores, box, sound, night.
- Library window (⌘L): thumbnails grouped by day, newest first; filter by zone and date; inspector; large view (←/→); delete / multi-delete; Show in Finder; Export… to a folder picked in a panel; drag out.
- **Not a person** (⇧⌘N, undoable) → learned false-positive box (see DETECTION_AND_PIGEONS.md Layer 7); listed and removable in Settings → Snapshots.
- Retention: 30 days and/or 2,000 snapshots by default (at least one limit on), at launch, hourly and after saves.

## 7. App behaviour
- **Settings window**: sidebar (Getting Started while setup is unfinished, General, Camera, Zones, Ignore Masks, Detection, Sounds, Tapo Hub, Snapshots, Advanced), card pages with "Label:" columns and ⓘ popovers. Each page edits a draft: **Save (⌘S) / Revert**, a dot on pages with unsaved changes, Save / Don't Save / Cancel when leaving a page or closing the window. Actions (shapes, Arm, Stop, imports, Connect, Forget, Calibrate) apply at once.
- **Detection page**: Sensitivity preset High / Balanced (default) / Strict, detect rate (2–15 fps, default 5), debug overlay, live counts. **Advanced**: every filter knob in tabs; changing one shows "Custom".
- **Getting Started**: 3 steps (camera live, ≥ 1 zone, sound + armed), ticked by real state; first run doesn't open the login sheet by itself.
- **Menu-bar shield** always present (armed / disarmed / muted / bell while playing): status, camera line, Stop, Arm/Disarm, Mute, Open, Library, Settings, Quit. Closing the window keeps the app running.
- Mac doesn't idle-sleep while armed (power assertion; display may sleep). **Start at login** (Settings → General, off by default).
- Help → **Export Diagnostics…** (version, macOS, settings, this run's last hour of logs; credentials redacted).
- Everything persists across launches except credentials (unless remembered in the Keychain) and mute.

## 8. Non-functional
- Person enters → sound: < 1 s (measured: sound 8–75 ms after the trigger).
- ~12–16 % of one core on the M4 (1080p main + detect at 5 fps); inference on the Neural Engine.
- LAN only, no telemetry; memory flat over long runs.

## 9. Not doing
Multiple cameras, video recording, cloud, push to phone, webcams, direct camera connections, iOS app.
