# SPDX-License-Identifier: GPL-3.0-or-later
"""Convert YOLOv9 (WongKinYiu/yolov9, GPL-3.0) PyTorch weights to a Core ML ML Program.

Output: an FP16 .mlpackage with
  input  "image"  : 640x640 RGB image, pixel values scaled by 1/255 inside the model
  output "output" : Float16/32 multi-array [1, 84, 8400]
                    rows 0..3  = cx, cy, w, h in input pixels (640 space)
                    rows 4..83 = 80 COCO class scores (sigmoid applied, no objectness)
No NMS inside the model. Decoding + NMS happen in Swift (YOLOPostprocess, Phase 2).

Why not the repo's export.py --include coreml? It writes the legacy NeuralNetwork
.mlmodel and quantizes with the old API. We want an ML Program (.mlpackage) with FP16
compute, so we trace the same way export.py does and call coremltools.convert directly.

Usage (from tools/convert_model/):  see README.md, or just run ./convert.sh
"""
from __future__ import annotations

import argparse
import functools
import hashlib
import json
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import torch


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def load_yolov9(weights: Path, repo: Path) -> torch.nn.Module:
    """Load a YOLOv9 checkpoint using the repo's own model code (the checkpoint is a pickle of it)."""
    sys.path.insert(0, str(repo))
    # torch >= 2.6 defaults to weights_only=True; the official checkpoints are full pickles.
    torch.load = functools.partial(torch.load, weights_only=False)  # type: ignore[assignment]
    from models.experimental import attempt_load  # noqa: E402  (from the YOLOv9 repo)
    from models.yolo import DDetect, Detect, DualDDetect, DualDetect  # noqa: E402

    model = attempt_load(str(weights), device=torch.device("cpu"), inplace=True, fuse=True)
    model.eval()
    for m in model.modules():
        if isinstance(m, (Detect, DDetect, DualDetect, DualDDetect)):
            m.inplace = False
            m.dynamic = False
            m.export = True
    return model


class RawOutput(torch.nn.Module):
    """Return only the decoded prediction tensor [1, 84, N]."""

    def __init__(self, model: torch.nn.Module):
        super().__init__()
        self.model = model

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        y = self.model(x)
        while isinstance(y, (list, tuple)):
            y = y[0]
        return y


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--weights", type=Path, required=True)
    ap.add_argument("--repo", type=Path, required=True, help="checkout of WongKinYiu/yolov9")
    ap.add_argument("--repo-commit", default="unknown")
    ap.add_argument("--labels", type=Path, required=True)
    ap.add_argument("--imgsz", type=int, default=640)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    labels = [l.strip() for l in args.labels.read_text().splitlines() if l.strip()]
    assert len(labels) == 80, f"expected 80 COCO labels, got {len(labels)}"

    model = load_yolov9(args.weights, args.repo)
    names = model.names if isinstance(model.names, list) else [model.names[i] for i in sorted(model.names)]
    assert names == labels, "coco80.txt does not match the checkpoint's class names"

    wrapped = RawOutput(model).eval()
    example = torch.zeros(1, 3, args.imgsz, args.imgsz)
    with torch.no_grad():
        y = wrapped(example)
        print(f"PyTorch output shape: {tuple(y.shape)}")
        traced = torch.jit.trace(wrapped, example, strict=False)

    mlmodel = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=example.shape, scale=1 / 255.0, bias=[0, 0, 0],
                             color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="output")],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.macOS15,
    )

    mlmodel.author = "Chien-Yao Wang, I-Hau Yeh, Hong-Yuan Mark Liao (YOLOv9); converted by NotifyMotion"
    mlmodel.license = "GPL-3.0"
    mlmodel.short_description = (
        f"YOLOv9-s COCO-80 detector, {args.imgsz}x{args.imgsz} RGB. Output [1,84,N]: cx,cy,w,h (input px) "
        "+ 80 sigmoid class scores. No NMS."
    )
    mlmodel.version = "yolov9-s-converted v0.1"
    meta = mlmodel.user_defined_metadata
    meta["source"] = "https://github.com/WongKinYiu/yolov9/releases/download/v0.1/yolov9-s-converted.pt"
    meta["source_sha256"] = sha256_file(args.weights)
    meta["repo_commit"] = args.repo_commit
    meta["imgsz"] = str(args.imgsz)
    meta["output_layout"] = "xywh_px+80cls_sigmoid"
    meta["names"] = json.dumps(labels)
    meta["converter"] = f"torch {torch.__version__}, coremltools {ct.__version__}, numpy {np.__version__}"

    args.out.parent.mkdir(parents=True, exist_ok=True)
    mlmodel.save(str(args.out))
    spec_out = mlmodel.get_spec().description.output[0]
    print(f"Saved {args.out}  output={spec_out.name} shape={list(spec_out.type.multiArrayType.shape)}")


if __name__ == "__main__":
    main()
