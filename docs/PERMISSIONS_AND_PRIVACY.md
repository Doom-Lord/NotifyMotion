# Permissions & privacy (least privilege)

App Sandbox, hardened runtime (Release). **Exactly two entitlements** (CI and `tools/release/make_release.sh` check):

| Entitlement | Why | Prompt |
|---|---|---|
| `com.apple.security.app-sandbox` | Sandbox | never |
| `com.apple.security.network.client` | RTSP to SecuritySpy; HTTPS to the Tapo hub if set up | never (see Local Network) |

Info.plist: `NSLocalNetworkUsageDescription` — "NotifyMotion connects to SecuritySpy, and to your Tapo hub
if you set one up, on your local network." Denied → clear message + button to System Settings → Privacy &
Security → Local Network.

**Deliberately not used:** Camera / USB (no webcam), Microphone (playback needs none), `network.server`
(no listening ports, hence no UDP RTP and no Tapo discovery), any file access outside the container (`files.user-selected.*`, removed 2026-11-30 with Export, sound import and Export Diagnostics), Notifications, Accessibility, Screen
Recording, Full Disk Access, Location, Contacts, Photos, Apple Events, Bluetooth, login-item helpers,
temporary sandbox exceptions. Adding any of them needs the owner's OK first (CLAUDE.md rule 1).

No-prompt system features in use: `SMAppService.mainApp` for Start at login (macOS shows a "Login Items
added" notice), a `PreventUserIdleSystemSleep` power assertion while armed (`pmset -g assertions`), Show in Finder
(`NSWorkspace`) on the container's snapshots.

## Prompts a user can see
| When | Prompt |
|---|---|
| First launch of a downloaded build | Gatekeeper "could not verify" → System Settings → Open Anyway (ad-hoc, not notarised) |
| First connection to SecuritySpy on another Mac | Local Network (none for localhost) |
| After an app update, with a remembered key or Tapo password | possibly a Keychain "wants to use your confidential information" (ad-hoc signature changed) → Always Allow |
| Start at login switched on | "Login Items added" notice |

Nothing else. (A system framework makes a silent Accessibility TCC preflight at launch, no prompt.)

## Credentials
- Memory only by default (cleared on quit), redacted in logs, never in settings.json, logs or crash reports.
- **SecuritySpy API key**: login sheet "Remember the API key in the Keychain" (**off** by default) → login-keychain item `com.doomlord.NotifyMotion.camera` / `login`, JSON `{"kind":"urlKey",…}`; settings.json holds only `rtsp.rememberLogin`. Settings → Camera → Forget Saved Key, or connecting without Remember, deletes it. An older camera username/password item is deleted at launch.
- **Tapo password**: "Remember the password in the Keychain" (**on** by default) → generic password `com.doomlord.NotifyMotion.tapo`, account = email. Email and hub IP are in settings.json; the password never is. Forget Hub, a new email or Remember off deletes it.
- Anyone using the Mac account can read these items in Keychain Access.

## Network
- Only the configured SecuritySpy address (RTSP over TCP) and, if set up, the Tapo hub's LAN address (HTTPS; its self-signed certificate accepted for that address only; mutual login, no MD5 "less secure" login). No telemetry, analytics, update checks or crash uploads.

## Data on disk
- `~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/`: `settings.json`, `Sounds/` (only older versions' imports and spoken alerts, unused), `Snapshots/<yyyy-MM-dd>/*.jpg` + `index.store`. JPEGs carry no EXIF/GPS. They leave only by a drag to Finder (or the user copying them from the folder Show in Finder opens). Retention deletes the oldest (30 days / 2,000 by default).
- Signing: ad-hoc (no Developer ID); README explains Open Anyway.
