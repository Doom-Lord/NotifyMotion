# Questions for Vikas

Write your answer under each question. Blank = Claude uses the **default**.

**Q1. Which Mac and macOS version will run NotifyMotion?** (e.g. "Mac mini M2, macOS 15")
Default: Apple silicon, minimum macOS 14.
Answer: **Mac mini M4, macOS 27.2.** → Deployment target macOS 15 (keeps it installable on older Macs, no needed API is newer); develop, test and benchmark on the M4 / macOS 27.2. Apple-silicon only (arm64) build is fine.

**Q2. GitHub: username/org and repo name? OK with GPL-3.0 licence?** (GPL is required if we bundle the original YOLOv9 — see LICENSING.md. MIT is possible with a different weights source.)
Default: repo `NotifyMotion` on your account, public, GPL-3.0.
Answer: **GitHub user `doomlord`, GPL-3.0 is OK.** → Public repo `doomlord/NotifyMotion`, bundle id `com.doomlord.NotifyMotion`, licence GPL-3.0-or-later.

**Q3. Does your camera have a sub-stream (`/Streaming/Channels/102`)?** Using it for detection saves CPU; main stream (101) for preview.
Default: use 101 for both; option in settings to add 102 as the detect stream.
Answer: **Unknown.** → Phase 1: after login, the app **probes** `/Streaming/Channels/102` (5 s timeout, same credentials). If it answers, show its resolution and offer "Use sub-stream for detection (saves CPU)" — default ON when found. If not, silently use 101 for both. Also a manual "Detect stream URL" field in Settings.

**Q4. When a zone triggers, should the sound play once, repeat a few times, or loop until you press Stop?**
Default: play once per trigger, cooldown 30 s.
Answer: **All three modes, plus built-in alerts.** → Per zone: Play once (default) / Repeat N times (2–10, gap 0–5 s) / Loop until Stop (with a big Stop button, menu-bar Stop, and a safety auto-stop after a configurable max, default 2 min). Ship ~8 built-in alerts (see PRD §5.1).

**Q5. Should the app live in the menu bar, keep running when the window is closed, and/or start at login?**
Default: menu-bar icon on; closing the window keeps it running; no auto-start.
Answer: **Default + a "Start at login" switch** (2026-11-29). → Menu-bar shield always shown (armed / disarmed / muted / bell while playing: Stop, Arm/Disarm, Mute, Open, Library, Settings, Quit); closing the window keeps the app running; Settings → General → "Start NotifyMotion at login" via `SMAppService.mainApp`, off by default.

**Q6. One output device for both zones, or a different speaker per zone?** (e.g. zone 1 = HomePod via AirPlay, zone 2 = Mac speakers)
Default: one device for all, per-zone override available.
Answer:

**Q7. Credentials: ask for both username and password every launch (nothing saved), or remember the username only?**
Default: nothing saved (as you asked).
Answer:

**Q8. Snapshot retention?**
Default: 30 days or 2,000 snapshots, whichever comes first.
Answer: (unanswered) → default used in Phase 5, both limits adjustable in Settings → Library.

**Q9. About the pigeons: do they land *inside* the areas you want to watch (ground, ledge, railing), or mostly fly through? Roughly how far is the area from the camera, and how big is a person in the picture (e.g. "about 1/4 of the frame height")?**
Answer: **Will share camera snapshots.** → Put them in `samples/` in this folder (subfolders `samples/pigeons/`, `samples/people/`, `samples/empty/`, `samples/night/`). `samples/` is **git-ignored** — they are pictures of your property and must never go to the public repo. Phase 3 uses them for the replay harness and to tune size/shape defaults.

**Q10. Does the camera switch to IR / black-and-white at night, and do you need it to work at night?**
Default: yes, same thresholds; night profile later if needed.
Answer: **Yes sometimes, mostly day.** → Night/IR profile moved INTO Phase 3 (auto-detect grayscale IR frames, separate threshold/size settings, defaults slightly stricter).

**Q11. Should detection be armed all the time, or on a schedule (e.g. only 22:00–07:00)?**
Default: manual Arm/Disarm, schedule added in Phase 7.
Answer:

**Q12. Do you have an Apple Developer account (for Developer ID signing / notarisation)?**
Default: no — ad-hoc signed builds.
Answer: **No** (2026-11-29). → v1.0.0 is ad-hoc signed with hardened runtime, not notarised; README and the DMG explain the Gatekeeper "Open Anyway" step.
