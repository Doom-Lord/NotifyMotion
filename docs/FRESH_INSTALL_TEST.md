# Fresh-account install test (v1.0 acceptance)

Goal: a clean install on a **new macOS user account** works end to end, and **only the expected
prompts** appear (Local Network; Camera only if the webcam is used). The table of expected prompts is
in [PERMISSIONS_AND_PRIVACY.md](PERMISSIONS_AND_PRIVACY.md).

Claude can't create or log into a macOS account, so the owner runs this list; Claude prepares the DMG
and reads the logs afterwards. Takes about 15 minutes. Write anything unexpected (a prompt, a
message, something that didn't work) next to the step.

## Before (in your normal account)
- [ ] Claude has put the release DMG at `/Users/Shared/NotifyMotion-1.0.0.dmg`, marked as downloaded
      (quarantine attribute), so Gatekeeper treats it like a download.
- [ ] Note the time: ____ (Claude filters the logs from here).

## 1. New account
- [ ] System Settings → Users & Groups → **Add User…**: *Standard* account, e.g. "NM Test".
- [ ] Log in to it (Apple menu → Log Out, or fast user switching). Skip the setup assistant questions.

## 2. Install
- [ ] Finder → Go → Go to Folder… `/Users/Shared` → open `NotifyMotion-1.0.0.dmg`.
- [ ] Drag **NotifyMotion** to **Applications** (a Standard user may be asked for an admin password to
      write to /Applications; alternatively make `~/Applications` and drag it there).
- [ ] Open NotifyMotion → the "could not verify" warning → **Done**.
- [ ] System Settings → Privacy & Security → *"NotifyMotion" was blocked…* → **Open Anyway** → password.
- [ ] NotifyMotion opens. **No other prompt so far** (write down any you see): ____

## 3. First run: Getting started
- [ ] Settings opens on **Getting Started** next to the main window, and there is **no login sheet**.
- [ ] A **shield** (with a slash = disarmed) is in the menu bar.
- [ ] Step 1 → **IP Camera…** → login sheet → enter the camera's URL/username/password, leave
      **Remember the login** off for now → Connect.
- [ ] **Local Network** prompt → **Allow**. (Expected.)
- [ ] The camera is live within a few seconds; step 1 gets a green tick.
- [ ] Step 2 → **Draw Zone** → click 4 points on the ground → click the first point. Tick.
- [ ] Step 3 → pick a sound for the zone → **Test** (you hear it) → **Arm**. Tick → **Done**; the guide disappears.

## 4. Works end to end
- [ ] Walk into the zone: the sound plays within about a second, the zone flashes.
- [ ] ⌘L → **Snapshot Library** shows the event (picture + crop).
- [ ] The menu-bar shield is filled (armed); its menu shows "Armed" and "Camera: live".
- [ ] Close the main window (red button). Walk into the zone again: the sound still plays.
      Menu-bar shield → **Open NotifyMotion** brings the window back.

## 5. Webcam (only if a USB webcam is plugged in)
- [ ] Settings → Camera → **Webcam** → **Camera** prompt → **Allow**. (Expected, only now.) Picture shows.
- [ ] Switch back to **IP camera** (login again).

## 6. Settings and restart
- [ ] Settings (⌘,) → General → **Start NotifyMotion at login** on → a "Login Items added" notice
      (a notice, not a question). Turn it off again.
- [ ] Help → **Export Diagnostics…** → save to Desktop. Open it: no password anywhere.
- [ ] Quit (menu-bar shield → Quit). Open again: the **login sheet** appears (Remember was off), the
      zone, sound and armed state are kept, the guide does not come back.
- [ ] On that login sheet tick **Remember the login in the Keychain** → Connect. Quit, open again: it
      connects without the sheet and **without a Keychain prompt**. Settings → Camera → **Forget Saved Login**.
- [ ] Optional (Tapo H200): Settings → Tapo Hub → Connect → Test Hub Alarm. No prompt besides Local Network.
- [ ] Any prompt in sections 3–6 besides Local Network (and Camera in 5)? ____

## 7. After
- [ ] Log out of the test account, back to yours; tell Claude the time you finished: ____
- [ ] Claude checks the TCC and app logs for the test account (prompts asked, permissions used).
- [ ] Then delete the test account (Users & Groups → ⓘ → Delete User, "Delete the home folder").
