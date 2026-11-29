# Release

`tools/release/make_release.sh` builds the Release configuration into `build/release`, checks it and
packs `dist/NotifyMotion-<version>.dmg` + `dist/SHA256SUMS.txt` (`dist/` is git-ignored).

Checks (the script stops on any failure):
- `codesign --verify --deep --strict`, hardened runtime flag present (ad-hoc signature, no Team ID).
- Entitlements are exactly the five in [docs/PERMISSIONS_AND_PRIVACY.md](../../docs/PERMISSIONS_AND_PRIVACY.md); no `get-task-allow`.
- No Debug-only code (`NOTIFYMOTION_DEBUG_*`, the snapshot simulator) in the binary.
- Only system libraries are linked (FFmpeg is static).

The version comes from `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.yml`.
The DMG holds the app, an Applications link, `LICENSE.txt`, `THIRD_PARTY_NOTICES.md` and a short
"READ ME FIRST" with the Gatekeeper step. There is no Developer ID, so the app is not notarised
(QUESTIONS.md Q12).

Publishing (after the fresh-account test in PROGRESS.md passes):
```sh
gh release create v<version> dist/NotifyMotion-<version>.dmg dist/SHA256SUMS.txt THIRD_PARTY_NOTICES.md \
  --title "NotifyMotion <version>" --notes-file <notes.md>
```
