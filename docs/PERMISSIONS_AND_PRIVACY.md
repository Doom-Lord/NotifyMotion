# Permissions & privacy (least privilege)

The app is **App Sandboxed** with **Hardened Runtime**. Only these entitlements:

| Entitlement | Why | When the user sees a prompt |
|---|---|---|
| `com.apple.security.app-sandbox` | Sandbox | never |
| `com.apple.security.network.client` | Outbound RTSP to the camera | never (but see Local Network below) |
| `com.apple.security.device.camera` | Webcam (C922) testing | only the first time the user picks **Webcam** as source |
| `com.apple.security.device.usb` | Send the UVC 50 Hz anti-flicker control request | never |
| `com.apple.security.files.user-selected.read-write` | Import a sound file via the open panel (read) and **Export…** snapshots into a folder the user picks in a panel (write). Replaced `read-only` in Phase 5 (owner agreed 2026-11-29); read-write includes read. | never (the panel is the consent) |

Info.plist usage strings:
- `NSCameraUsageDescription` — "NotifyMotion uses your webcam only when you select it as the camera source, to detect people. Video never leaves your Mac."
- `NSLocalNetworkUsageDescription` — "NotifyMotion connects to your IP camera on your local network." (macOS 15+ shows a Local Network prompt the first time we connect to a LAN address; unavoidable for an IP camera. Handle the "denied" case with a clear message and a button to open System Settings → Privacy & Security → Local Network.)

**Explicitly NOT used:**
- ❌ Microphone (`device.audio-input`) — capture sessions are video-only; audio playback needs no permission.
- ❌ `network.server` — we don't listen on any port.
- ❌ Notifications — off in v1. If added later (Phase 7, opt-in), request only when the user enables it.
- ❌ Accessibility, Screen Recording, Full Disk Access, Location, Contacts, Photos, Apple Events, Bluetooth.
- ❌ Login item helper unless the user asks (then use `SMAppService.mainApp`, which shows only a system notice, no permission).
- ❌ Temporary sandbox exceptions of any kind.

Request camera permission **lazily** (`AVCaptureDevice.requestAccess` only when Webcam is chosen). If the user only ever uses RTSP, they never see a camera prompt.

## Privacy
- Credentials: memory only, cleared on quit, redacted in logs, never in settings/crash reports.
- No telemetry, analytics, update checks or crash uploads. Zero outbound connections except to the configured camera host.
- Snapshots stay in the app container (`~/Library/Containers/<bundle-id>/Data/Library/Application Support/NotifyMotion/Snapshots/<yyyy-MM-dd>/`, index `Snapshots/index.store`). The JPEGs carry no EXIF/GPS metadata. They leave the container only through **Export…** (a folder the user picks) or a drag to Finder. Retention deletes the oldest automatically (30 days / 2,000 by default, Settings → Library). README tells the user where they are and how to wipe them.
- Code-signing: Developer ID if available; otherwise ad-hoc signed local builds (README explains the Gatekeeper "Open anyway" step).
