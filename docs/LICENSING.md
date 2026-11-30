# Licensing

The app is **GPL-3.0-or-later** (`LICENSE`), because it bundles a GPL-3.0 model.

| Component | Licence | Notes |
|---|---|---|
| YOLOv9-s weights (`yolov9-s-converted.pt`, WongKinYiu/yolov9 v0.1) → `Resources/Models/yolov9-s.mlpackage` | GPL-3.0 | Converted reproducibly by `tools/convert_model/` (checksums in `CHECKSUMS.md`); the `.mlpackage` is committed so the app builds without Python. |
| COCO-80 label names (`coco80.txt`) | CC BY 4.0 (dataset) | Attributed. |
| FFmpeg (libavformat/libavcodec/libavutil, minimal) | LGPL-2.1+ | Built without `--enable-gpl` / `--enable-nonfree`, **statically linked** (see DECISIONS.md). Relinking is possible from the public source + `Vendor/FFmpeg/build.sh` (pinned version and source link in `Vendor/FFmpeg/README.md`). |
| Built-in tones (`tools/make_sounds`) | CC0, own work | 7 synthesised tones (no spoken alerts or imports since 2026-11-30). |
| `modern-buzzer.caf` | GPL-3.0-or-later, the owner's own work | Added 2026-11-30 as a bundled tone. |
| App icon (`App/Assets.xcassets/AppIcon.appiconset`) | CC0, own work | Committed PNGs. |
| Test fixture photos | CC0 (Wikimedia) | `Tests/Fixtures/images/SOURCES.md`. Never the owner's `samples/`. |

Don't add: Ultralytics models (YOLOv8/11/…, AGPL-3.0), YOLO-NAS / Frigate+ weights (non-redistributable).

Required: every third-party piece in `THIRD_PARTY_NOTICES.md` and the About window (`ThirdPartyComponents.swift`);
README "Licence" section; each Swift file starts with `// SPDX-License-Identifier: GPL-3.0-or-later`.
