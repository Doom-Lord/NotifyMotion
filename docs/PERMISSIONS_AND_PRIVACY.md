# Permissions & privacy (least privilege)

The app is **App Sandboxed** with **Hardened Runtime**. Only these entitlements:

| Entitlement | Why | When the user sees a prompt |
|---|---|---|
| `com.apple.security.app-sandbox` | Sandbox | never |
| `com.apple.security.network.client` | Outbound RTSP to SecuritySpy's re-stream; HTTPS to the Tapo hub if one is set up | never (but see Local Network below) |
| `com.apple.security.files.user-selected.read-write` | Import a sound file via the open panel (read) and **Export…** snapshots into a folder the user picks in a panel (write). Replaced `read-only` in Phase 5 (owner agreed 2026-11-29); read-write includes read. | never (the panel is the consent) |

Info.plist usage strings:
- `NSLocalNetworkUsageDescription` — "NotifyMotion connects to your IP camera, and to your Tapo hub if you set one up, on your local network." (macOS 15+ shows a Local Network prompt the first time we connect to a LAN address; unavoidable for an IP camera. Handle the "denied" case with a clear message and a button to open System Settings → Privacy & Security → Local Network.)

**Explicitly NOT used:**
- ❌ Camera (`device.camera`, `NSCameraUsageDescription`) and USB (`device.usb`): webcam support (and its UVC anti-flicker request) was removed on 2026-11-30 (owner request), so the app never asks for camera access.
- ❌ Microphone (`device.audio-input`) — audio playback needs no permission.
- ❌ `network.server` — we don't listen on any port.
- ❌ Notifications — off in v1. If added later (Phase 7, opt-in), request only when the user enables it.
- ❌ Accessibility, Screen Recording, Full Disk Access, Location, Contacts, Photos, Apple Events, Bluetooth.
- ❌ Login item helper. **"Start at login"** (Q5, Phase 6, off by default) uses `SMAppService.mainApp`: no helper, no entitlement, no permission prompt; macOS shows a "Login Items added" notice and lists it in System Settings → General → Login Items.
- Power: a `PreventUserIdleSystemSleep` assertion while armed (IOKit, no entitlement, no prompt; visible in `pmset -g assertions`).
- ❌ Temporary sandbox exceptions of any kind.

## Expected prompts on a fresh user account (v1.0 acceptance)
| When | Prompt | Required? |
|---|---|---|
| First launch of the downloaded DMG build | Gatekeeper: "Apple could not verify…" → System Settings → Privacy & Security → **Open Anyway** | yes (ad-hoc, not notarised; not a TCC permission) |
| First connection to SecuritySpy on another Mac on the LAN | **Local Network** ("NotifyMotion would like to find and connect to devices on your local network") | only when SecuritySpy is not on this Mac (localhost needs no prompt) |
| First launch after an app update, with a remembered Tapo password or camera login | possibly a **Keychain** "NotifyMotion wants to use your confidential information…" (ad-hoc builds: the item's access list names the old signature); **Always Allow** | only with the Tapo hub + Remember |
| "Start at login" switched on | system notice "Login Items added" (no question) | only if turned on |
| Export…, Import…, Export Diagnostics… | the open/save panel itself (no extra prompt) | only when used |
Nothing else: no Camera, Microphone, Notifications, Accessibility, Screen Recording, Files & Folders, Bluetooth or Location prompt. (A silent Accessibility *preflight* by a system framework shows in the TCC log at launch, without a prompt; see PROGRESS.md.)

## Privacy
- Credentials: memory only by default (cleared on quit), redacted in logs, never in settings.json, diagnostics or crash reports; the two opt-in Keychain exceptions below are the only place they are ever saved.
  **Camera key exception** (owner-approved 2026-11-29): the login sheet's "Remember the API key in the
  Keychain" (**off** by default) saves the SecuritySpy API key as one login-keychain item (service
  `com.doomlord.NotifyMotion.camera`, account `login`, JSON `{"kind":"urlKey",…}`); the next launch reads it
  and connects without the sheet. settings.json only holds `rtsp.rememberLogin`. Settings → Camera → Forget
  Saved Key deletes it; connecting without Remember deletes it too. A camera username + password item
  remembered before SecuritySpy-only (2026-11-30) is deleted at the next launch. Anyone using the Mac account can read it in Keychain Access.
  **Tapo exception** (owner-approved 2026-11-29): the **Tapo account password** for the hub siren is saved
  in the login **Keychain** (generic password, service `com.doomlord.NotifyMotion.tapo`, account = the
  email) when "Remember the password in the Keychain" is on (default), so the siren works after a
  restart. Off = memory only. The email and hub IP are in settings.json; the password never is.
  Forget Hub, a new email or turning Remember off deletes the item. The camera login is saved only through its own "Remember" (above).
- Tapo hub: HTTPS straight to the hub's LAN address, no cloud. Its self-signed certificate is accepted for
  that address only; the login is mutual (the hub proves it knows the password before we send our proof),
  and the old unencrypted MD5 login is not implemented, so a fake hub can't harvest the password hash.
- No telemetry, analytics, update checks or crash uploads. Zero outbound connections except to the configured camera host (and the Tapo hub's LAN address, if set up).
- Snapshots stay in the app container (`~/Library/Containers/<bundle-id>/Data/Library/Application Support/NotifyMotion/Snapshots/<yyyy-MM-dd>/`, index `Snapshots/index.store`). The JPEGs carry no EXIF/GPS metadata. They leave the container only through **Export…** (a folder the user picks) or a drag to Finder. Retention deletes the oldest automatically (30 days / 2,000 by default, Settings → Snapshots). README tells the user where they are and how to wipe them.
- Code-signing: Developer ID if available; otherwise ad-hoc signed local builds (README explains the Gatekeeper "Open anyway" step). v1.0.0 is ad-hoc (Q12).
- **Export Diagnostics…** (Help menu) writes settings + this run's log lines (subsystem only, `OSLogStore` of the current process, no entitlement) to a file the user picks; URLs never hold credentials and a final pass replaces any `user:pass@` with `user:***@`.
