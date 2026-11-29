# tools/convert_model — YOLOv9 → Core ML

Reproducibly converts the original **YOLOv9-s** weights (WongKinYiu/yolov9, GPL-3.0) into the
FP16 Core ML model the app bundles at `Resources/Models/yolov9-s.mlpackage`, and regenerates
the Python reference fixtures in `Tests/Fixtures/`.

The converted model is committed to the repo, so **you only need this to regenerate it**.

## Run
```sh
brew install python@3.12      # if needed
tools/convert_model/convert.sh
```
The script:
1. creates `.venv` (Python 3.12) from the pinned `requirements.txt` (`requirements.lock.txt` = full freeze),
2. clones `WongKinYiu/yolov9` at a pinned commit into `work/` (git-ignored),
3. downloads `yolov9-s-converted.pt` from the v0.1 release and **verifies its SHA-256**,
4. `convert.py`: loads it with the repo's model code, `torch.jit.trace` at 1×3×640×640, then
   `coremltools.convert` → ML Program, FP16 compute, macOS 15 target,
5. `prepare_fixture_images.py`: downloads 3 CC0 photos from Wikimedia Commons, removes EXIF, downscales to ≤ 1280 px,
6. `reference.py`: runs PyTorch (FP32) **and** Core ML (FP16) on them and writes `Tests/Fixtures/yolov9-s_expected.json`.

## Model interface
| | |
|---|---|
| Input `image` | 640×640 RGB image (`CVPixelBuffer`), the model scales pixels by 1/255 |
| Output `output` | multi-array `[1, 84, 8400]`: rows 0–3 = cx, cy, w, h in 640-input pixels; rows 4–83 = 80 COCO class scores (already sigmoid, no objectness) |
| NMS | not in the model. Done in Swift (Phase 2) |

Anchors/strides are baked in for 640×640. A 320 input needs a separate conversion with `--imgsz 320`.

## Why not `export.py --include coreml`?
The YOLOv9 repo's exporter writes a legacy NeuralNetwork `.mlmodel` and quantizes it with the
deprecated API. We need an ML Program `.mlpackage` with FP16 compute, so `convert.py` traces
the same way and calls `coremltools.convert` directly (the fallback documented in docs/PHASES.md).

## Fixture JSON
Per image: letterbox parameters, `expected_coreml` / `expected_torch` detections (person + bird,
conf ≥ 0.25, class-wise NMS IoU 0.45, boxes in original pixels and normalised), an `agreement`
summary, and `raw_coreml_candidates` (every output column whose best class score ≥ 0.25, enough
to rebuild the tensor and unit-test the Swift postprocess without running the model).

Checksums: [CHECKSUMS.md](CHECKSUMS.md).
