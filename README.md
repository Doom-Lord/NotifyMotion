# NotifyMotion

A small, private macOS app that watches **one camera** through **SecuritySpy**,
runs a bundled **YOLOv9** person detector fully on your Mac, and plays a sound you choose, on the
speaker you choose, when a **person** (not a pigeon) walks into one of two zones you draw. It keeps
still JPEG snapshots of the events that played a sound.

No video recording. No cloud. No account. No telemetry. It works with the internet unplugged.

![Main window: live camera, two zones, a person boxed in a zone](docs/images/main.jpg)

- **Person detection on the Neural Engine**: YOLOv9-s, 5 checks per second, around 12–16 % of one CPU core.
- **Two zones** drawn on the picture; a person counts when their feet are inside. Up to four ignore masks.
- **Pigeon defence** with one Sensitivity setting (High / Balanced / Strict): score, size, bird veto, a second look at full resolution,
  and "Not a person" to teach it about a statue or a coat on a hook ([how it works](docs/DETECTION_AND_PIGEONS.md)).
- **Per-zone sound**: 7 built-in tones, 3 spoken alerts, or your own file; play once, repeat, or loop
  until Stop; on any output (Mac speakers, USB, HDMI, AirPlay), with fallback when a speaker disappears.
- **Snapshot library** of every event that played a sound, kept 30 days / 2,000 snapshots by default.
- **Menu-bar shield** shows whether it's armed; closing the window keeps it watching.

## Requirements
- A Mac with Apple silicon (M1 or later), macOS 15 Sequoia or later.
- [SecuritySpy](https://www.bensoftware.com/securityspy/) with the camera already added, on this Mac or
  another one on your network. NotifyMotion watches SecuritySpy's re-stream (H.264 RTSP over TCP), so
  the camera keeps one connection: SecuritySpy's. It doesn't connect to cameras directly.

## Install
1. Download `NotifyMotion-1.0.0.dmg` from the [latest release](https://github.com/Doom-Lord/NotifyMotion/releases/latest),
   open it and drag **NotifyMotion** to **Applications**.
2. The app is **ad-hoc signed, not notarised** (this is a free hobby project without a paid Apple
   developer account), so the first time macOS refuses to open it:
   - Open NotifyMotion once and click **Done** in the warning.
   - Open **System Settings → Privacy & Security**, scroll down to *"NotifyMotion" was blocked…*,
     click **Open Anyway** and confirm with your password.
   - Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/NotifyMotion.app`
3. Optional: check the download against `SHA256SUMS.txt` from the release: `shasum -a 256 NotifyMotion-1.0.0.dmg`.

You can also build it yourself from source (below); then there is no Gatekeeper step.

## Setup guide
The main window is just the camera picture: it keeps the video's shape when you resize it (no black
bars), the title bar shows the camera, frame rates and small status badges (last trigger, Armed,
a sound playing, speaker missing, night mode, ⓘ details), and right-clicking the picture opens a short
menu. Everything you set up is in **Settings** (⌘, or the ⚙ in the title bar), one page per topic.

The first time you open NotifyMotion, Settings opens on a **Getting Started** page that walks
you through three steps. Each step ticks itself off when it's done; you can skip it and bring it back
later in **Settings → General**.

1. **Choose your camera.**
   - In SecuritySpy choose **Window → URL Generator**: Video "H.264 RTSP", Audio "None", a web account
     with Live permission, Authentication type "API key". Paste the Result into NotifyMotion's sheet:
     the key moves into the API key field and is never saved in the settings file. By default
     NotifyMotion asks for the key at every launch and keeps it in memory only. Tick **Remember the API
     key in the Keychain** to have it reconnect by itself after a restart or power cut (Settings →
     Camera → Forget Saved Key removes it). If SecuritySpy is on another Mac, macOS asks once for
     **Local Network** access: click **Allow** (if you clicked "Don't Allow", turn NotifyMotion on in
     System Settings → Privacy & Security → Local Network).
2. **Draw a zone** from **Settings → Zones**: **Add Zone…** (or **Edit Shape**) brings the main
   window forward and you draw on its big picture; its title bar shows the hint and Cancel / Done,
   and finishing goes back to Settings. Click points on the ground where people walk and click the first point again
   (or press Return). Dragging on an empty picture draws a rectangle. Drag points to adjust, click
   an edge to add a point, Delete removes one, Esc cancels. A second zone and per-zone rules are on the
   same page; ignore masks (areas that never count, e.g. a TV or a poster) are in **Settings → Ignore Masks**.
3. **Pick a sound and arm.** Each zone has its own sound (Test plays it). **Arm** turns sounds on;
   disarmed, detection keeps running and the zone still flashes, so you can tune without noise.

**Optional: a Tapo hub siren.** If you have a TP-Link Tapo hub with a siren (H200), NotifyMotion
can ring it too: **Settings → Tapo Hub**, enter the hub's IP address (give it a fixed address in your
router) and the email and password of your Tapo app account, then **Connect**. Pick the hub's siren
sound, volume and how long it rings, and press **Test Hub Alarm**. With **Ring the Tapo hub's siren when a
zone triggers** on, every zone rings the hub with its sound (armed and not muted); a zone's sound settings
have an **Also ring the hub's siren** switch to leave it out.
Stop Sound, Disarm and Mute stop the siren. NotifyMotion talks to the hub directly on your network,
no cloud and no Python. If the login is refused although the password is right, turn on Tapo app →
Me → Tapo Lab → **Third-Party Compatibility**. The older H100 hub isn't supported yet.

![Settings → Zones](docs/images/settings-zones.jpg)

### Everyday use
- **Arm / Disarm**: the Armed badge in the title bar, Settings → Sounds, the Alarm menu, the menu-bar shield, or ⌘⇧A. **Stop a sound**: the red
  Stop button over the picture, the menu-bar bell, or ⌘. (any open NotifyMotion window).
  **Mute** for 15 minutes, 1 hour or until re-armed.
- While armed, the Mac doesn't go to sleep on its own (the display still can).
- **Closing the window keeps NotifyMotion running.** Quit from the menu-bar shield or ⌘Q.
  **Start at login**: Settings → General (macOS shows a notice in Login Items). To reconnect without you after a
  restart or power cut, tick **Remember the API key in the Keychain** on the login sheet.
- **Snapshot Library** (⌘L): every event that played a sound, grouped by day, filter by zone and
  date. Select one and press **⇧⌘N** ("Not a person") to stop a still object from triggering again.
  Export… copies the pictures to a folder you pick.
- **Settings → Detection**: one **Sensitivity** setting. **Balanced** (default) sounds on the first frame a
  person is in a zone, after a second look at full resolution. **High** also catches far or partly hidden
  people. **Strict** waits for 3 confident frames (the most cautious). **Settings → Advanced** lists every
  detection filter; **Debug overlay** (Settings → Detection, or right-click the picture) shows why each box was or wasn't counted.

![Snapshot library](docs/images/library.jpg)

## Privacy
NotifyMotion is built to know as little as possible and to keep all of it on your Mac.
- **Nothing leaves your Mac.** No telemetry, analytics, crash uploads or update checks. The only
  network connections are to the SecuritySpy address you enter (RTSP over TCP, on this Mac or your local network) and,
  if you set one up, to your Tapo hub's address (HTTPS on your local network).
- **The SecuritySpy API key is not stored unless you ask**: memory only, gone when you quit; with
  "Remember the API key" it is in your Keychain (anyone using your Mac account can see it in Keychain
  Access). Never in a file or a log (logs show `auth=***`).
- **The Tapo hub password** (only if you set up a hub) is saved in your **Keychain** while
  "Remember the password in the Keychain" is on, so the siren works after a restart; turn it off to
  keep it in memory only. **Forget Hub** removes it. It is never in a file or a log.
- **No recording.** Only still JPEG snapshots of events that played a sound, with no location or
  other metadata. They stay in the app's own folder until retention deletes them, you delete them,
  or you export them.
- **Least permissions.** App Sandbox and Hardened Runtime with three entitlements (sandbox, network client,
  files you pick in a panel). The only permission prompt is **Local Network** (SecuritySpy on another Mac). The camera
  and microphone permissions are never used.
  Details: [docs/PERMISSIONS_AND_PRIVACY.md](docs/PERMISSIONS_AND_PRIVACY.md).
- **Help → Export Diagnostics…** writes a text file with your settings and this run's log, for a bug
  report. It contains your SecuritySpy address and zones, never the API key. It is only written
  where you save it.

## Where your data lives
Everything is inside the app's sandbox container:
```
~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/
  settings.json           zones, sounds, filters, retention, arm state (no passwords)
  Snapshots/<yyyy-MM-dd>/ <id>.jpg (annotated frame) + <id>_crop.jpg (the person)
  Snapshots/index.store   snapshot index (SwiftData)
  Sounds/                 sounds you imported, and the spoken alerts rendered on first use
```
Snapshots are about 0.8–0.9 MB each at 1080p (2,000 ≈ 1.7 GB); Settings → Snapshots shows the size and
the retention limits.

## Uninstall
1. If you turned on **Start at login**, turn it off in Settings → General.
2. Quit NotifyMotion (menu-bar shield → Quit).
3. Delete `/Applications/NotifyMotion.app`.
4. Delete its data (settings, snapshots, imported sounds):
   `rm -rf ~/Library/Containers/com.doomlord.NotifyMotion`
5. Optional, forget its permissions: `tccutil reset All com.doomlord.NotifyMotion`
   (Local Network is listed in System Settings → Privacy & Security → Local Network).
6. If you used "Remember" for the Tapo hub or the SecuritySpy API key:
   `security delete-generic-password -s com.doomlord.NotifyMotion.tapo` and
   `security delete-generic-password -s com.doomlord.NotifyMotion.camera`
   (or Forget Hub in Settings → Tapo Hub / Forget Saved Key in Settings → Camera before deleting the app).

## Build from source
Requirements: Xcode 16 or later (developed with Xcode 27.2 on macOS 27.2) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
```sh
xcodegen generate
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -configuration Debug -derivedDataPath build build
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -derivedDataPath build test
open build/Build/Products/Debug/NotifyMotion.app
```
Release DMG (ad-hoc signed, hardened runtime): `tools/release/make_release.sh` (see [tools/release/](tools/release/README.md)).

The Core ML model is committed in `Resources/Models/`, so building needs no Python; to regenerate it see
[tools/convert_model/](tools/convert_model/README.md). FFmpeg (minimal LGPL build, RTSP demux only) is
committed as a static `Vendor/FFmpeg/FFmpeg.xcframework`; to rebuild or relink it run `Vendor/FFmpeg/build.sh`
(see [Vendor/FFmpeg/README.md](Vendor/FFmpeg/README.md)). Other tools: a local RTSP test server
([tools/rtsp_test_server/](tools/rtsp_test_server/README.md)), a replay harness for tuning the filters
on your own pictures (`tools/replay`), a model benchmark (`tools/bench_model`), and generators for the
alert tones and the icon. Design and progress notes: [docs/](docs/), [PROGRESS.md](PROGRESS.md).

## Licence
NotifyMotion is licensed under **GPL-3.0-or-later** (see [LICENSE](LICENSE)), because it
bundles a model derived from the GPL-3.0 [YOLOv9](https://github.com/WongKinYiu/yolov9)
weights. Third-party components (YOLOv9, COCO labels, FFmpeg under LGPL-2.1+) are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and in the app's About window.
