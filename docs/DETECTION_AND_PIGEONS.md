# Detection pipeline & pigeon defence

A sound plays only when a confirmed **person** is in a zone and every filter below agrees. Every knob is
in Settings → Advanced; the debug overlay shows which layer rejected each box. Layer numbers are cited in
code comments — keep them stable.

## Sensitivity presets (Settings → Detection)
Balanced is the default. On the owner's clips YOLOv9 never scored a pigeon above 0.47 as a person, so the
score gate plus the second look stop them; stricter layers cost real people (e.g. someone behind the gate
bars, flickering 0.27–0.73) and time. A preset sets only these knobs; changing one in Advanced shows "Custom".

| Knob | High | **Balanced (default)** | Strict (old v1.0 defaults) |
|---|---|---|---|
| minScore / threshold (median of last 5) | 0.35 / 0.35 | **0.50 / 0.50** | 0.50 / 0.70 |
| Persistence frames | 1 | **1** (first frame + second look) | 3 |
| minHeight (day / night) | 3 % | **6 %** | 6 % |
| Aspect ratio h/w min | 0.4 | **0.5** | 0.9 |
| Second look | on, ≥ 0.5 | **on, ≥ 0.6** | on, ≥ 0.6 |
| Night: threshold / extra frames | +0.05 / +0 | **+0.05 / +0** | +0.05 / +1 |

Same for all presets: detect 5 fps · model 640 with ROI crop · minArea / maxArea 0.4 % / 60 % · max aspect 4.5 ·
bird veto IoU ≥ 0.4, bird ≥ 0.4 · cooldown / re-arm 30 s / 5 s. Zones may override confidence, size,
persistence, cooldown and trigger mode (nil = Advanced value).

## Layers
- **Layer 0 — only `person` triggers.** Birds (class 14) are detected and tracked as negative evidence and for the debug overlay.
- **Layer 1 — ignore masks** (≤ 4): a detection whose bottom-centre is in a mask is ignored. Zones go on the ground, so the feet rule already ignores pigeons on walls above.
- **Layer 2 — size & shape** (normalised): minArea, maxArea, minHeight, aspect ratio h/w. **Calibrate size** (zone page): stand in the zone 5 s → suggests minHeight = 0.5 × your box height. The per-frame filter uses the smallest zone minHeight; each zone checks its own.
- **Layer 3 — confidence**: per-frame `minScore`; a track is confirmed when the median of its last 5 scores ≥ `threshold`.
- **Layer 4 — persistence**: greedy IoU tracker (IoU ≥ 0.3, track dies after 1.5 s unseen); feet in the zone for ≥ N consecutive detect frames; optional `minDwell`. Rejected boxes don't enter the tracker, so a miss resets the count.
- **Layer 5 — bird veto**: a bird ≥ 0.4 overlapping the person box with IoU ≥ 0.4 discards that person for the frame.
- **Layer 6 — second look**: before firing, re-run the model on a crop of the full-resolution main frame (box + 30 %, min 160 px); need person ≥ the preset value and person > bird. Once per track; a fail blocks it and retries after 3 s.
- **Layer 7 — learned false positives**: "Not a person" stores the box; later detections with IoU ≥ 0.6 that are stationary (moved < 2 % in 10 s) are suppressed. Also stationary suppression: a confirmed track that hasn't moved > 2 % for 5 min stops re-triggering.
- **Layer 8 — cooldown**: per zone (30 s); re-arms when the zone has been empty for `rearmAfter` (5 s) or the cooldown expires.

## ROI crop
Detection crops the newest main-stream frame to the enabled zones' bounds (+15 % margin, +35 % frame-height
headroom above, min 640 px) before letterboxing to 640, so far people get more pixels. No crop when the
zones cover ≥ 90 % of the frame (e.g. two zones far apart — see PROGRESS.md known issues).

## Night / IR
Once a second the detect frame's CbCr plane is sampled (~2,000 points, top 10 % skipped for the clock overlay)
→ RMS distance from neutral chroma. Night when < 1.5 for 10 s, day when > 2.5 for 10 s; the first reading
decides at once. Mode: Automatic / Never / Always (Advanced). At night the preset's night threshold and
extra frames apply; the main night risk is insects near the IR LEDs (persistence + second look). No real IR
sample yet.

## Tuning
`tools/replay` runs the real chain (ROI, filters, tracker, zones, second look) over images or clips and
prints per-layer reject counts — e.g. `tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people`
(see `tools/replay/README.md`). Live: turn on the debug overlay and watch the rejection reasons; count
"Not a person" presses.
