# Permissions & privacy (least privilege)

App Sandbox, hardened runtime (Release). **Exactly three entitlements** (`tools/release/make_release.sh` checks):

| Entitlement | Why | Prompt |
|---|---|---|
| `com.apple.security.app-sandbox` | Sandbox | never |
| `com.apple.security.network.client` | RTSP to SecuritySpy; HTTPS to the Tapo hub if set up | never (see Local Network) |
| `com.apple.security.files.user-selected.read-write` | Sound import (open panel) and snapshot Export… (folder panel) | never (the panel is the consent) |

Info.plist: `NSLocalNetworkUsageDescription` — "NotifyMotion connects to your IP camera, and to your Tapo hub
if you set one up, on your local network." Denied → clear message + button to System Settings → Privacy &
Security → Local Network.

**Deliberately not used:** Camera / USB (no webcam), Microphone (playback needs none), `network.server`
(no listening ports, hence no UDP RTP and no Tapo discovery), Notifications, Accessibility, Screen
Recording, Full Disk Access, Location, Contacts, Photos, Apple Events, Bluetooth, login-item helpers,
temporary sandbox exceptions. Adding any of them needs the owner's OK first (CLAUDE.md rule 1).

No-prompt system features in use: `SMAppService.mainApp` for Start at login (macOS shows a "Login Items
added" notice), a `PreventUserIdleSystemSleep` power assertion while armed (`pmset -g assertions`),
`OSLogStore` of the current process for Export Diagnostics.

## Prompts a user can see
| When | Prompt |
|---|---|
| First launch of a downloaded build | Gatekeeper "could not verify" → System Settings → Open Anyway (ad-hoc, not notarised) |
| First connection to SecuritySpy on another Mac | Local Network (none for localhost) |
| After an app update, with a remembered key or Tapo password | possibly a Keychain "wants to use your confidential information" (ad-hoc signature changed) → Always Allow |
| Start at login switched on | "Login Items added" notice |
| Import / Export / Export Diagnostics | the panel itself |

Nothing else. (A system framework makes a silent Accessibility TCC preflight at launch, no prompt.)

## Credentials
- Memory only by default (cleared on quit), redacted in logs, never in settings.json, diagnostics or crash reports.
- **SecuritySpy API key**: login sheet "Remember the API key in the Keychain" (**off** by default) → login-keychain item `com.doomlord.NotifyMotion.camera` / `login`, JSON `{"kind":"urlKey",…}`; settings.json holds only `rtsp.rememberLogin`. Settings → Camera → Forget Saved Key, or connecting without Remember, deletes it. An older camera username/password item is deleted at launch.
- **Tapo password**: "Remember the password in the Keychain" (**on** by default) → generic password `com.doomlord.NotifyMotion.tapo`, account = email. Email and hub IP are in settings.json; the password never is. Forget Hub, a new email or Remember off deletes it.
- Anyone using the Mac account can read these items in Keychain Access.

## Network
- Only the configured SecuritySpy address (RTSP over TCP) and, if set up, the Tapo hub's LAN address (HTTPS; its self-signed certificate accepted for that address only; mutual login, no MD5 "less secure" login). No telemetry, analytics, update checks or crash uploads.

## Data on disk
- `~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/`: `settings.json`, `Sounds/` (imports, spoken alerts), `Snapshots/<yyyy-MM-dd>/*.jpg` + `index.store`. JPEGs carry no EXIF/GPS. They leave only via Export… or a drag to Finder. Retention deletes the oldest (30 days / 2,000 by default).
- Export Diagnostics: settings + this run's last hour of app logs to a file the user picks; credentials are redacted at the source, and a final pass replaces any `user:pass@` in RTSP URLs.
- Signing: ad-hoc (no Developer ID); README explains Open Anyway.
