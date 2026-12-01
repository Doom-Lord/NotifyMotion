# Detection pipeline & pigeon defence

A sound plays only when a confirmed **person** is in the zone or crosses the line. The chain is short on purpose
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
   the box (IoU ≥ 0.3) scores ≥ **0.60** and beats every animal overlapping it (a pigeon, a dog…; the crop keeps person + COCO's 10 animals, so a bicycle or backpack can't veto).
   A fail is retried after **3 s** while someone is still in the zone (grey: `second look failed`, with the
   score); leaving the zone clears the wait.
4. **Cooldown**: after a trigger the zone is quiet for its cooldown (default **30 s**), or until it has
   been empty for its **re-arm** time (the zone's *Re-arm when empty*, default **5 s**, Off = never early). Boxes in the zone meanwhile are green (noted `cooldown` in replay; the preview shows cooldowns only as title-bar badges).

## Line crossing
Only when a line is drawn. Persons scoring ≥ the line's min confidence (global unless set) go through a
minimal tracker: greedy match to the last frame's tracks by IoU ≥ **0.3**, then the rest by the nearest
feet point within **10 %** of the frame width; a track unseen for **1.5 s** is forgotten. Each track keeps
its last feet point that was off the line (a point exactly on it has no side and is skipped).
A **crossing** is the move from that point (≤ 1.5 s old) to the current feet point going across the
segment P1P2 (sides by the sign of the cross product; through an end counts, beside it doesn't). It counts
when its direction matches the line's (Both / A → B / B → A) and the track hasn't fired that direction
yet. The best crosser gets the same **second look** as the zone (one look if it is also the zone's
person). Pass → the line fires (`Line A→B`) and its cooldown starts (default **10 s**: crossings
meanwhile are green, noted `crossed A→B · line cooldown` in replay, `crossed A→B` on the debug overlay); fail → no event, and that track isn't re-checked
for **3 s**. Jitter on the line: the reverse crossing falls in the cooldown, the same direction is used up.
Grey reason without a zone: `not crossing the line`.

**Where to draw it** (owner clips, 2026-11-30): the feet must be *seen* on both sides within 1.5 s. A line
on the gate's own threshold never fires: the gate swings inward and hides whoever steps through it, and
outside the bars people are missed or cut off at the waist (the box bottom isn't the feet). Both clips had
feet only on the courtyard side. Drawn across the open paving ~1 m inside the gate (normalised
(0.40, 0.91) → (0.90, 0.91) on this camera) the replay fires once in each clip (entry A→B, exit B→A,
second look 0.91 / 0.95) and stays quiet on `samples/pigeons` and `samples/empty`. Check a new position with
`tools/replay/run.sh --settings … --verbose`: each box shows its feet point and side (`@x,y A|B`).

Constants: second-look padding 0.3, min 160 px, retry 3 s;
re-arm default 5 s (per zone); line: track match IoU 0.3 / 10 % width, loss 1.5 s. Settings: min
confidence and second look (Settings → Detection), the zone's and the line's own min confidence and
cooldown, the line's direction.

## Whole frame
Detection always looks at the whole frame (owner, 2026-11-30), letterboxed to 640, so every person in the
picture gets a box (grey `outside the zone` when they don't count). The old crop around the zone and the
line (+15 % margin, +35 % headroom) found the same people on the owner's clips but, with only a zone
drawn, missed everyone at the gate and on the street.

## Night / IR
No separate night profile: an IR picture goes through the same chain. The main night risk is insects
near the IR LEDs, which the second look stops. No real IR sample yet.

## Tuning
`tools/replay` runs the real chain (score and zone, second look, cooldown) over images or clips and
prints reject counts per reason — e.g. `tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people`
(see `tools/replay/README.md`). Live: turn on the debug overlay and watch the rejection reasons.

Replay on the owner's samples after the change (2026-11-30): pigeons 140 frames, 2 boxes in the zone,
both failed the second look, 0 triggers; people clip 2 triggers (4.4 s and 19.0 s, the second after the
zone had been empty 5 s); night and empty stills 0 boxes. Batch 2 (line crossing): same zone results; a
line across the courtyard at y 0.6 (both ways) fires 2 × A→B on the people clip (5.0 s, 21.4 s), 0 on the
pigeons. Batch 4 (one stream; replay now detects on the full frame instead of a 640×360 copy): the same
0 / 2 zone triggers with the same scores.
