# Checksums

| File | SHA-256 |
|---|---|
| `yolov9-s-converted.pt` (input, release v0.1, 15,044,442 bytes) | `09bf9ca4adef37944f4406455b5b81b451c1e67307916e4702da68cda4d3e46d` |
| `yolov9-s.mlpackage/Data/com.apple.CoreML/weights/weight.bin` (FP16 weights) | `c5448ebba5087c036f4395807ca07c8db0aa57c7f1a3e9785dde1d50c06162d0` |
| `yolov9-s.mlpackage/Data/com.apple.CoreML/model.mlmodel` (as committed) | `ae8b5649883172e1ac9bd7e0345fdbe0d2fc0c1eccabd8fbd545f94aa3fb89d3` |
| `yolov9-s.mlpackage/Manifest.json` (as committed) | `0225423b38b8018b8972fa98c234b128ba44352969da2790e156d24a45e75956` |

**Reproducibility:** `weight.bin` is byte-identical on every run of `convert.sh`.
`Manifest.json` and `model.mlmodel` contain identifiers that coremltools generates at random, so
their hashes change on every conversion even though the model is the same. Compare `weight.bin`.

Environment: macOS 27.2 arm64, Python 3.12, torch 2.7.0, coremltools 9.0, numpy 2.2.6
(full list in `requirements.lock.txt`). YOLOv9 repo commit `5b1ea9a8b3f0ffe4fe0e203ec6232d788bb3fcff`.
