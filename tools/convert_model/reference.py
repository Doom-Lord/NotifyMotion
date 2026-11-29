# SPDX-License-Identifier: GPL-3.0-or-later
"""Python reference for YOLOv9 detection, used to produce Swift test fixtures (Phase 2).

For each image it:
  1. letterboxes to 640x640 (algorithm documented in the JSON, YOLO's letterbox with auto=False),
  2. runs the PyTorch model (FP32) and the converted Core ML model (FP16, via coremltools),
  3. post-processes: best class per anchor, confidence >= 0.25, keep person(0)/bird(14),
     class-wise NMS IoU 0.45, map boxes back to original image pixels,
  4. stores the expected detections from both, plus the sparse raw Core ML output columns
     whose best class score >= 0.25 (enough to rebuild the tensor for postprocess tests).
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import coremltools as ct
import cv2
import numpy as np
import torch
import torchvision
from PIL import Image

from convert import RawOutput, load_yolov9, sha256_file

IMGSZ = 640
CONF = 0.25
IOU = 0.45
KEEP_CLASSES = (0, 14)  # person, bird
PAD_VALUE = 114


def letterbox(rgb: np.ndarray, size: int = IMGSZ):
    h, w = rgb.shape[:2]
    scale = min(size / w, size / h)
    new_w, new_h = round(w * scale), round(h * scale)
    pad_x, pad_y = (size - new_w) / 2, (size - new_h) / 2
    left, top = round(pad_x - 0.1), round(pad_y - 0.1)
    right, bottom = size - new_w - left, size - new_h - top
    resized = cv2.resize(rgb, (new_w, new_h), interpolation=cv2.INTER_LINEAR) if (new_w, new_h) != (w, h) else rgb
    boxed = cv2.copyMakeBorder(resized, top, bottom, left, right, cv2.BORDER_CONSTANT, value=(PAD_VALUE,) * 3)
    return boxed, {"scale": scale, "pad_left": left, "pad_top": top, "resized_w": new_w, "resized_h": new_h}


def postprocess(pred: np.ndarray, lb: dict, orig_w: int, orig_h: int, labels: list[str]) -> list[dict]:
    """pred: [84, N] float32."""
    p = torch.from_numpy(pred.astype(np.float32)).T  # [N, 84]
    boxes_xywh, scores = p[:, :4], p[:, 4:]
    conf, cls = scores.max(1)
    keep = conf >= CONF
    keep &= torch.isin(cls, torch.tensor(KEEP_CLASSES))
    boxes_xywh, conf, cls = boxes_xywh[keep], conf[keep], cls[keep]
    xyxy = torch.cat([boxes_xywh[:, :2] - boxes_xywh[:, 2:] / 2, boxes_xywh[:, :2] + boxes_xywh[:, 2:] / 2], 1)
    idx = torchvision.ops.batched_nms(xyxy, conf, cls, IOU)
    out = []
    for i in idx.tolist():
        x1, y1, x2, y2 = xyxy[i].tolist()
        # undo letterbox → original pixels, clipped
        x1 = min(max((x1 - lb["pad_left"]) / lb["scale"], 0), orig_w)
        x2 = min(max((x2 - lb["pad_left"]) / lb["scale"], 0), orig_w)
        y1 = min(max((y1 - lb["pad_top"]) / lb["scale"], 0), orig_h)
        y2 = min(max((y2 - lb["pad_top"]) / lb["scale"], 0), orig_h)
        c = int(cls[i])
        out.append({
            "class": c, "label": labels[c], "score": round(float(conf[i]), 5),
            "box_xyxy_px": [round(v, 2) for v in (x1, y1, x2, y2)],
            "box_xywh_norm": [round(v, 6) for v in (x1 / orig_w, y1 / orig_h, (x2 - x1) / orig_w, (y2 - y1) / orig_h)],
        })
    return out


def match_stats(a: list[dict], b: list[dict]) -> dict:
    """Greedy match same-class boxes between two detection lists; report max deviations."""
    used, box_dev, score_dev, matched = set(), 0.0, 0.0, 0
    for da in a:
        best, best_d = None, 1e9
        for j, db in enumerate(b):
            if j in used or db["class"] != da["class"]:
                continue
            d = max(abs(x - y) for x, y in zip(da["box_xyxy_px"], db["box_xyxy_px"]))
            if d < best_d:
                best, best_d = j, d
        if best is not None and best_d < 20:
            used.add(best)
            matched += 1
            box_dev = max(box_dev, best_d)
            score_dev = max(score_dev, abs(da["score"] - b[best]["score"]))
    return {"torch_count": len(a), "coreml_count": len(b), "matched": matched,
            "max_box_dev_px": round(box_dev, 3), "max_score_dev": round(score_dev, 5)}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--weights", type=Path, required=True)
    ap.add_argument("--repo", type=Path, required=True)
    ap.add_argument("--mlpackage", type=Path, required=True)
    ap.add_argument("--labels", type=Path, required=True)
    ap.add_argument("--images", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    labels = [l.strip() for l in args.labels.read_text().splitlines() if l.strip()]
    torch_model = RawOutput(load_yolov9(args.weights, args.repo)).eval()
    ml = ct.models.MLModel(str(args.mlpackage), compute_units=ct.ComputeUnit.CPU_ONLY)

    results = []
    for path in sorted(args.images.glob("*.jpg")):
        bgr = cv2.imread(str(path), cv2.IMREAD_COLOR)
        rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
        h, w = rgb.shape[:2]
        boxed, lb = letterbox(rgb)

        with torch.no_grad():
            t_in = torch.from_numpy(boxed).permute(2, 0, 1).float().unsqueeze(0) / 255.0
            t_pred = torch_model(t_in)[0].numpy()
        c_pred = np.asarray(ml.predict({"image": Image.fromarray(boxed)})["output"], dtype=np.float32)[0]

        t_det = postprocess(t_pred, lb, w, h, labels)
        c_det = postprocess(c_pred, lb, w, h, labels)
        best = c_pred[4:].max(0)
        cand = np.nonzero(best >= CONF)[0]
        results.append({
            "image": path.name, "width": w, "height": h, "letterbox": lb,
            "expected_torch": t_det, "expected_coreml": c_det,
            "agreement": match_stats(t_det, c_det),
            "raw_coreml_candidates": [{"index": int(i), "values": [round(float(v), 4) for v in c_pred[:, i]]} for i in cand],
        })
        print(f"{path.name}: {w}x{h}  torch={len(t_det)} coreml={len(c_det)}  {results[-1]['agreement']}")
        for d in c_det:
            print(f"    {d['label']:>6} {d['score']:.2f} {d['box_xyxy_px']}")

    doc = {
        "model": args.mlpackage.name,
        "weights_sha256": sha256_file(args.weights),
        "imgsz": IMGSZ,
        "num_anchors": int(c_pred.shape[1]),
        "output_layout": "rows 0-3 cx,cy,w,h in 640 input px; rows 4-83 sigmoid class scores; no objectness",
        "preprocess": ("Decode JPEG → RGB. Letterbox: scale=min(640/w,640/h); new=round(w*s),round(h*s); "
                       "resize bilinear (cv2.INTER_LINEAR); pad_left=round((640-new_w)/2-0.1), "
                       "pad_top=round((640-new_h)/2-0.1); pad colour (114,114,114). Model divides by 255 itself."),
        "postprocess": {"conf": CONF, "iou": IOU, "keep_classes": list(KEEP_CLASSES),
                         "rule": "best class per anchor (argmax of 80); keep if score>=conf and class in keep_classes; "
                                 "class-wise NMS; undo letterbox; clip to image"},
        "images": results,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(doc, indent=1) + "\n")
    print(f"Wrote {args.out}")


if __name__ == "__main__":
    main()
