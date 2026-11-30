# Detection pipeline & pigeon defence

A sound plays only when a confirmed **person** is in the zone. The chain is short on purpose
(simplification, 2026-11-30): on the owner's clips YOLOv9 never scored a pigeon above
0.47 as a person, so the score gate plus the second look stop them; the old extra layers (tracker,
persistence, size and shape, bird veto, ignore masks, night profile, learned boxes) cost real people and
time without stopping anything the second look didn't. The debug overlay shows why each grey box was rejected.

## The chain (per detect frame, 5 fps by default)
1. **Only `person` triggers.** Birds (class 14) are detected too, but only drawn in the debug overlay.
2. **Score and feet.** A person box counts when its score is ≥ the zone's min confidence (the global
   **0.50** unless the zone sets its own) and the **bottom-centre of the box** (the feet) is inside the zone.
   The zone's rule can loosen this: **Legs inside** (lower 40 % of the box overlaps the zone; for feet hidden
   behind gate bars) or **Any overlap** (any part of the box; pigeons on a wall above the zone can count again).
   Grey reasons: `low score`, `outside the zone`.
3. **Second look** on the zone's best person: the model runs again on a crop of the full-resolution
   frame (box + 30 % on every side, at least 160 px). It passes when the best person overlapping
   the box (IoU ≥ 0.3) scores ≥ **0.60** and beats every other class overlapping it (a pigeon, a dog…).
   A fail is retried after **3 s** while someone is still in the zone (grey: `second look failed`, with the
   score); leaving the zone clears the wait.
4. **Cooldown**: after a trigger the zone is quiet for its cooldown (default **30 s**), or until it has
   been empty for its **re-arm** time (the zone's *Re-arm when empty*, default **5 s**, Off = never early). Boxes in the zone meanwhile are green (noted `cooldown` in replay; the preview shows cooldowns only as title-bar badges).

## Line crossing (removed 2026-11-30)
The crossing line was removed (owner, 2026-11-30): at this gate whoever steps through is hidden by the
gate leaf or the bars, so feet were rarely seen on both sides within the tracker's 1.5 s and real entries
were missed. The code is in git history (before the commit "Remove the crossing line"). A gate-open
detector (structure change of the gate leaf against a "closed" reference) is in the Backlog.

Constants: ROI margin 0.15, headroom 0.35, min 640 px; second-look padding 0.3, min 160 px, retry 3 s;
re-arm default 5 s (per zone). Settings: min confidence and second look (Settings → Detection), the
zone's own min confidence, cooldown and re-arm.

## ROI crop
Detection crops the frame to the zone's bounds (+15 % margin, +35 % frame-height headroom above, min 640 px) before letterboxing to 640, so far people get more pixels. No crop when the
zone covers ≥ 90 % of the frame.

## Night / IR
No separate night profile: an IR picture goes through the same chain. The main night risk is insects
near the IR LEDs, which the second look stops. No real IR sample yet.

## Tuning
`tools/replay` runs the real chain (ROI, score and zone, second look, cooldown) over images or clips and
prints reject counts per reason — e.g. `tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people`
(see `tools/replay/README.md`). Live: turn on the debug overlay and watch the rejection reasons.

Replay on the owner's samples after the change (2026-11-30): pigeons 140 frames, 2 boxes in the zone,
both failed the second look, 0 triggers; people clip 2 triggers (4.4 s and 19.0 s, the second after the
zone had been empty 5 s); night and empty stills 0 boxes. Batch 4 (one stream; replay now detects on the full frame instead of a 640×360 copy): the same
0 / 2 zone triggers with the same scores.
