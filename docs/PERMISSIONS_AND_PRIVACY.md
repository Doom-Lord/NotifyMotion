# Permissions & privacy (least privilege)

App Sandbox, hardened runtime (Release). **Exactly two entitlements** (the CI workflow checks):

| Entitlement | Why | Prompt |
|---|---|---|
| `com.apple.security.app-sandbox` | Sandbox | never |
| `com.apple.security.network.client` | RTSP to SecuritySpy (+ its `++triggermd` HTTP command when enabled) | never (see Local Network) |

Info.plist: `NSLocalNetworkUsageDescription` — "NotifyMotion connects to SecuritySpy on your
local network." Denied → clear message + button to System Settings → Privacy &
Security → Local Network.

**Deliberately not used:** Camera / USB (no webcam), Microphone (playback needs none), `network.server`
(no listening ports, hence no UDP RTP), any file access outside the container (`files.user-selected.*`, removed 2026-11-30 with Export, sound import and Export Diagnostics), Notifications, Accessibility, Screen
Recording, Full Disk Access, Location, Contacts, Photos, Apple Events, Bluetooth, login-item helpers,
temporary sandbox exceptions. Adding any of them needs the owner's OK first (CLAUDE.md rule 1).

No-prompt system features in use: `SMAppService.mainApp` for Start at login (macOS shows a "Login Items
added" notice), a `PreventUserIdleSystemSleep` power assertion while armed (`pmset -g assertions`), Show in Finder
(`NSWorkspace`) on the container's snapshots.

## Prompts a user can see
| When | Prompt |
|---|---|
| First connection to SecuritySpy on another Mac | Local Network (none for localhost) |
| Start at login switched on | "Login Items added" notice |

Nothing else. (A system framework makes a silent Accessibility TCC preflight at launch, no prompt.)

## Credentials
- **SecuritySpy token** (owner decision 2026-11-30, DECISIONS.md): saved in `settings.json` as part of the URL (`rtsp.url` = `…&auth=<token>`), in the sandbox container. Use a **resource token** (scoped to this one stream URL) rather than an account API key. Anyone using the Mac account can read the file. A `user:pass@` part is never saved.
- **Never logged or shown**: log lines, FFmpeg messages, About and error text show `auth=***` / `user:***@` (`RTSPURL.redacted`, `LogRedaction`); the login sheet and Settings → Camera show the URL with `auth=***`.
- **No Keychain** since 2026-11-30. A key an older build remembered (item `com.doomlord.NotifyMotion.camera` / `login`) is read once, moved into settings.json and the item deleted (`LegacyCameraKey`, only while the old file still says `rememberLogin: true`); an ad-hoc rebuild may show one last "wants to use your confidential information" prompt for it: Allow moves the key, Deny → the login sheet asks once). The Tapo hub's old item (`com.doomlord.NotifyMotion.tapo`) is no longer touched: `security delete-generic-password -s com.doomlord.NotifyMotion.tapo` removes it if it is still there.

## Network
- Only the configured SecuritySpy address: RTSP over TCP, and, when "Also trigger SecuritySpy recording" is on, one HTTP GET `++triggermd` per trigger to the same host and port (the token in its query, never logged). No telemetry, analytics, update checks or crash uploads.

## Data on disk
- `~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/`: `settings.json` (with the SecuritySpy URL and its token), `Sounds/` (only older versions' imports and spoken alerts, unused), `Snapshots/<yyyy-MM-dd>/*.jpg` + `index.store`. JPEGs carry no EXIF/GPS. They leave only by a drag to Finder (or the user copying them from the folder Show in Finder opens). Retention deletes the oldest (30 days / 2,000 by default).
- Signing: ad-hoc (no Developer ID); built and copied locally, so no Gatekeeper quarantine step.
