# Third-party notices

NotifyMotion is licensed under GPL-3.0-or-later. It includes or is derived from the
components below. This list is also shown in the app's **About** window.

## YOLOv9 model weights (bundled as Core ML)
- **What:** `Resources/Models/yolov9-s.mlpackage` is converted (FP16 Core ML) from
  `yolov9-s-converted.pt`, release v0.1.
- **Source:** https://github.com/WongKinYiu/yolov9 (release: https://github.com/WongKinYiu/yolov9/releases/tag/v0.1)
- **Authors:** Chien-Yao Wang, I-Hau Yeh, Hong-Yuan Mark Liao. "YOLOv9: Learning What You Want to Learn Using Programmable Gradient Information" (2024).
- **Licence:** GPL-3.0 (https://github.com/WongKinYiu/yolov9/blob/main/LICENSE.md)
- **Conversion:** reproducible script in `tools/convert_model/`. SHA-256 checksums in `tools/convert_model/CHECKSUMS.md`.

## COCO class labels
- **What:** `Resources/Models/coco80.txt`, the 80 COCO category names.
- **Source:** https://cocodataset.org
- **Licence:** COCO annotations are CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/). © COCO Consortium.

## Build/convert-time tools (not shipped in the app)
| Tool | Licence | Use |
|---|---|---|
| YOLOv9 repository code (WongKinYiu/yolov9) | GPL-3.0 | Model definition used during conversion (fetched at a pinned commit) |
| PyTorch | BSD-3-Clause | Loading weights for conversion |
| coremltools | BSD-3-Clause | PyTorch → Core ML conversion |
| XcodeGen | MIT | Generating the Xcode project |

## Test fixtures (in the repo, not shipped in the app)
- `Tests/Fixtures/images/*.jpg`: downscaled copies of three **CC0** photos from Wikimedia Commons
  (authors PookieFugglestein, Eminence190, RobertKixmiller). Sources are in `Tests/Fixtures/images/SOURCES.md`.

## Planned (added when they land)
- FFmpeg (LGPL-2.1+, minimal RTSP demux build): Phase 1
- Built-in alert sounds (own work, CC0, generated in-repo): Phase 4
