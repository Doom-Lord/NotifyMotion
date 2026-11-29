# Licensing plan

## The model
Frigate today recommends **YOLOv9** models for most hardware (its Frigate+ models are
YOLOv9/YOLO-NAS but those are proprietary, trained by the Frigate team and downloaded
with an API key — we can NOT redistribute them). The open path Frigate documents is to
export the **original YOLOv9 from WongKinYiu/yolov9** (COCO-80 labels) — that's what we bundle.

- Source: https://github.com/WongKinYiu/yolov9 — **GPL-3.0**.
- Weights: `yolov9-s-converted.pt` (default) from that repo's v0.1 release. (Phase 2 benchmark: -s at 640 needs ~5 ms CPU per inference on the M4's Neural Engine, so `-t` isn't needed.)
- We convert to Core ML with a reproducible script in `tools/convert_model/` (pinned Python deps, `uv`/`requirements.txt`) and **commit the resulting `.mlpackage`** (FP16, ~15 MB) so the app builds without Python.
- Labels: COCO-80 names (CC BY 4.0 dataset annotations; label names are not copyrightable in practice, attribute anyway).

## Therefore: repo licence = **GPL-3.0-or-later**
Bundling GPL-3.0 weights/derivative into the app means the app is distributed under
GPL-3.0. That fits a public open-source repo perfectly. `LICENSE` = full GPL-3.0 text.

Alternatives (only if I say so in QUESTIONS.md Q2):
- **MIT**: use `MultimediaTechLab/YOLO` (the YOLOv9 authors' MIT re-implementation) weights. Lets the app be MIT. Verify weight licence at the time.
- Do **not** use Ultralytics (YOLOv8/11/26, AGPL-3.0) or YOLO-NAS (Deci weights, non-commercial licence) — licence friction.

## Other third-party pieces
| Component | Licence | Notes |
|---|---|---|
| FFmpeg (libavformat/libavcodec/libavutil, minimal) | LGPL-2.1+ | Built **without** `--enable-gpl`/`--enable-nonfree`. **Statically linked** `FFmpeg.xcframework` (decided in Phase 1: ad-hoc builds have no Team ID, so hardened-runtime library validation rejects embedded dylibs; static keeps validation on). LGPL §6 relinking is satisfied because the whole app is public GPL source with the build script. Keep build script + exact source version + a link to the source tarball in `Vendor/FFmpeg/`. (GPL-3.0 app is compatible with LGPL.) |
| Default sounds | CC0 | Generate them ourselves (e.g. synthesised chimes with a script) or use CC0 sources; record origin. |
| App icon | own work | Generated in-repo. |

## Required files
- `LICENSE` (GPL-3.0), `THIRD_PARTY_NOTICES.md` (every component above, with licence text or link and source URL), README "Licence" section, an **About** window in the app listing them.
- Each Swift file header: `// SPDX-License-Identifier: GPL-3.0-or-later`.
