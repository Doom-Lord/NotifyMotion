# Detection pipeline & pigeon false-alarm defence

Pigeons cause false alarms in three ways: (1) the model mislabels a bird (often close
to the lens, blurred, or a group) as `person`; (2) a real tiny/far detection flickers
for one frame; (3) a bird sits on a ledge that sits inside a zone polygon.
We stack cheap, independent filters so that **a sound only plays when every layer agrees**.
Every layer is configurable, defaults are sensible, and the debug overlay shows exactly
which layer rejected what — tuning is visual, not guesswork.

## Layer 0 — Only `person` can trigger
Only class 0 (`person`) can ever fire a zone. Birds (class 14) are still detected and
tracked — they are useful as **negative evidence** (layer 5) and for the debug overlay.

## Layer 1 — Masks (where pigeons sit)
- **Ignore masks**: polygons drawn on the preview (ledges, roof edges, wires, feeders). A detection whose bottom-centre is in a mask is ignored. Up to 4 masks.
- Zones should be drawn on the **ground** where people walk; feet-point rule (bottom-centre of box) means a pigeon on a wall above the zone doesn't count even if its box overlaps.

## Layer 2 — Size & shape (per zone, normalised to frame)
- `minArea` (default 0.4 % of frame) and `maxArea` (default 60 %).
- `minHeight` (default 6 % of frame height).
- `aspectRatio = h / w`, default allowed range **0.5 – 4.5** (v1.0: 0.9; see the presets below). Standing/walking people are tall; pigeons are wide-or-square. Range is wide enough for a crouching person; user can tighten.
- **Calibrate size** button (Phase 3): user stands in the zone (or picks a past snapshot), app records their box height → suggests `minHeight = 0.5 × that`.

## Layer 3 — Confidence: per-frame AND per-track (Frigate's approach)
- `minScore` (default 0.50): detections below are dropped before tracking.
- `threshold` (Balanced 0.50 = no separate gate, Strict 0.70): a track only becomes a "confirmed person" when the **median score over its last 5 detections** ≥ threshold. One lucky high-scoring frame isn't enough; one unlucky low frame doesn't kill a real person.

## Layer 4 — Persistence (time-in-zone)
- IoU tracker (greedy matching, IoU ≥ 0.3, track dies after 1.5 s unseen).
- A zone triggers only when a **confirmed** person track has its feet point inside the zone for **≥ N consecutive detect frames** (Balanced 1 with the second look as the confirmation; Strict 3 at 5 fps ≈ 0.6 s) — Frigate calls this "inertia". With Strict, pigeons flapping through or single-frame glitches never make it; with Balanced/High the score gate and the second look do that job (no pigeon scored above 0.47 as a person on the owner's clips).
- Optional `minDwell` seconds (default 0) for "loitering" style zones.

## Layer 5 — Bird-overlap veto
If a `bird` detection with score ≥ 0.4 overlaps the person box with IoU ≥ 0.4 in the same frame, that person detection is discarded for that frame (the model is unsure what it is).

## Layer 6 — Second-look verification (crop re-check)
When a track is about to fire, crop the person box from the **full-resolution** frame
(with 30 % padding, min 160 px), run the model again on just that crop, and require
`person ≥ 0.6` in the re-check (and `person score > bird score`). Costs one extra
inference per alarm (~10 ms on ANE), eliminates most small/far mislabels. Default **on**.

## Layer 7 — Learned false positives ("Not a person")
- Pressing **Not a person** on a snapshot stores its box (normalised) in a false-positive list.
- Future detections with IoU ≥ 0.6 to a stored FP box **and** that are stationary (moved < 2 % in 10 s) are suppressed. Real people walk through; a statue, plant, or a regular pigeon perch does not move. List is viewable/clearable in Settings.
- Also: **stationary suppression** — a confirmed person track that hasn't moved > 2 % for 5 min stops re-triggering (cooldown handles the rest).

## Layer 8 — Cooldown
Per zone (default 30 s) after a sound plays. Re-arms only after the zone has been empty for `rearmAfter` (default 5 s) OR the cooldown expires — prevents one person standing there from looping alarms.

## Night / IR
Hikvision IR at night produces grayscale, noisier images; insects and moths near the IR LEDs look like birds/flecks. **Night profile (Phase 3, required)**: separate `threshold` (+0.05), `minHeight` and persistence (+1 frame) that apply when the frame is near-grayscale (auto-detected via chroma variance with hysteresis). Pigeons roost at night, so the main night risk is insects/spider webs near the lens — persistence + second-look handle those.
- Implemented (Phase 3): once a second the detect frame's CbCr plane is sampled (~2,000 points, top 10 % skipped for the clock overlay) → RMS distance from neutral chroma. Night when it stays **< 1.5 for 10 s**, day again when it stays **> 2.5 for 10 s**; the first reading decides at once. The owner's colour samples measure 2.8–6.0 (the dawn "night" sample is low-light *colour*, 2.8), a grayscale copy 0.0. Mode: Automatic / Never / Always (Settings → Advanced).

## Defaults summary (Settings → Advanced)
**v1.1: Sensitivity presets.** Settings → Advanced shows High / Balanced / Strict; every knob below is behind
"Show all settings" (changing one shows "Custom"). Balanced is the default. Why: on the owner's clips YOLOv9 never
scored a pigeon above 0.47, so the score gate alone stops them, while the stricter layers cost real people
(the man behind the gate, flickering 0.27–0.73, never fired) and time (3 frames ≈ 0.4–0.6 s, longer when a frame flickers).
A preset sets only the knobs in this table; zones, masks, bird veto, cooldown, ROI and learned boxes stay.
v1.0 files whose knobs still match the old defaults (= Strict) move to Balanced on first launch; hand-tuned ones stay.

| Knob | High | **Balanced (default)** | Strict (= v1.0 defaults) |
|---|---|---|---|
| minScore / threshold (median of last 5) | 0.35 / 0.35 | **0.50 / 0.50** | 0.50 / 0.70 |
| Persistence frames | 1 | **1** (first frame + second look) | 3 |
| minHeight (day / night) | 3 % | **6 %** | 6 % |
| Aspect ratio h/w min | 0.4 | **0.5** (crouching / bending people) | 0.9 |
| Second look | on, ≥ 0.5 | **on, ≥ 0.6** | on, ≥ 0.6 |
| Night: threshold / extra frames | +0.05 / +0 | **+0.05 / +0** | +0.05 / +1 |

Not in the presets (same for all): detect 5 fps · model 640, ROI crop around zones · minArea / maxArea 0.4 % / 60 % ·
max aspect 4.5 · bird veto IoU ≥ 0.4, bird ≥ 0.4 · cooldown / re-arm 30 s / 5 s.

## Test plan for pigeons (Phase 3)
1. Unit tests per layer with synthetic detections.
2. A `tools/replay` mode: run the pipeline over a folder of JPEGs/short clips the user saves (snapshots of pigeons + of people) and print per-layer reject counts. Tune defaults until pigeons → 0 alarms, people → 100 %.
3. Live: debug overlay on for a day; count "Not a person" presses.

Phase 3 results are in PROGRESS.md (replay table). Layer 7's **Not a Person** button is on each snapshot (Library inspector, large view ⇧⌘N, context menu; Undo on the same snapshot); the learned boxes are listed in Settings → Library (remove one, Clear All) and the matching rules are in Settings → Advanced.
