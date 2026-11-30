# tools/replay

Runs the app's real detection chain (`FrameProcessor`: ROI crop → YOLOv9 → score → feet in the
zone / crossing the line → second look → cooldown) over still images and video clips, and prints reject counts per reason
and triggers. Use it to tune the pigeon defence on your own snapshots.

```
tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people
tools/replay/run.sh --whole-frame samples/pigeons            # worst case: the whole picture is a zone
tools/replay/run.sh --whole-frame --set minScore=0.4 samples/pigeons   # try a different default
tools/replay/run.sh --settings … --verbose --dump /tmp/dump samples/people   # per-frame lines + annotated JPEGs
```

- Inputs: files or folders of `.jpg/.png/.heic` stills and `.mp4/.m4v/.mov` clips. The folder name is the
  group in the totals table (e.g. `samples/pigeons`, `samples/people`). A still is fed as `--repeat` frames (default 5 = 1 s).
- The zone, the line and the filters come from an `AppSettings` JSON (`--settings`), e.g. a copy of the app's
  `~/Library/Containers/com.doomlord.NotifyMotion/Data/Library/Application Support/NotifyMotion/settings.json`,
  or a hand-written file with just a `zone` (normalised `points`) and/or a `line` (`start`, `end` as `[x, y]`, `direction` both / aToB / bToA). An older file (schema < 5, with `zones`)
  is converted like the app does: its first enabled zone. `--set key=value` overrides any `FilterSettings` field.
- Like the app with a detect stream, detection runs on a 640×360 copy and the original frame is used for
  ROI and second-look crops (`--detect-size full` to detect on the original).
- `samples/` is git-ignored: never commit the owner's pictures or settings made from them.
- Not sandboxed and not shipped; built by its own scheme (`replay`, Release).
