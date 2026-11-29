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

## FFmpeg (libavformat, libavcodec, libavutil), minimal build, statically linked
- **What:** RTSP/RTP/SDP demuxing and H.264/H.265 parsing for IP cameras. Video decoding is done by
  Apple VideoToolbox, not FFmpeg. Built by `Vendor/FFmpeg/build.sh` with only the rtsp/rtp/sdp
  demuxers, tcp/udp/rtp protocols and h264/hevc parsers enabled; no GPL or non-free parts.
- **Version:** FFmpeg 9.1 (libavformat 63.16.100, libavcodec 63.24.100, libavutil 61.19.100), sources unmodified.
- **Source:** https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz (SHA-256 `1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433`), project home https://ffmpeg.org
- **Licence:** GNU Lesser General Public License v2.1 or later (https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html).
  FFmpeg is a trademark of Fabrice Bellard. © the FFmpeg developers.
- **Relinking:** NotifyMotion's full source is public (GPL-3.0-or-later). To relink with a modified
  FFmpeg, rebuild `Vendor/FFmpeg/FFmpeg.xcframework` with `build.sh` and rebuild the app; see `Vendor/FFmpeg/README.md`.

## python-kasa (protocol logic ported to Swift)
- **What:** `Sources/Audio/TapoProtocol.swift` and `Sources/Audio/TapoHubClient.swift` (the Tapo hub
  siren) are a Swift port of python-kasa's `transports/sslaestransport.py` (HTTPS login handshake,
  AES-128-CBC `securePassthrough`, `Tapo_tag`), `protocols/smartcamprotocol.py` (`multipleRequest`) and
  `smartcam/modules/alarm.py` (siren commands). No python-kasa code or Python runtime ships in the app.
  `tools/tapo_test_hub/server.py` (a fake hub for tests, not shipped) follows the same protocol.
- **Source:** https://github.com/python-kasa/python-kasa (read 2026-11-29, `master`)
- **Licence:** GNU General Public License v3.0 (https://github.com/python-kasa/python-kasa/blob/master/LICENSE).
  © the python-kasa developers (originally pyHS100, © 2016 GadgetReactor). Compatible with NotifyMotion's GPL-3.0-or-later.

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
  The README screenshots in `docs/images/` show the app streaming the people-and-pigeons photo (CC0) from the local test server.

## Own work
- `Resources/Sounds/*.caf` (7 built-in alert tones): own work, **CC0**, synthesised by `tools/make_sounds/make_sounds.swift` (pure math, reproducible).
- `App/Assets.xcassets/AppIcon.appiconset` (app icon): own work, **CC0**, drawn by `tools/make_icon/make_icon.swift` (Core Graphics only, reproducible).
  Spoken alerts are not distributed: the app renders them on the user's Mac with the system voice at first use.

