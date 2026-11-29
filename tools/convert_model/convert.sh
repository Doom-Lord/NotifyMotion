#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Reproducible YOLOv9-s → Core ML conversion. Run from anywhere; needs python3.12 + git + curl.
set -euo pipefail
cd "$(dirname "$0")"

YOLOV9_REPO=https://github.com/WongKinYiu/yolov9.git
YOLOV9_COMMIT=5b1ea9a8b3f0ffe4fe0e203ec6232d788bb3fcff
WEIGHTS_URL=https://github.com/WongKinYiu/yolov9/releases/download/v0.1/yolov9-s-converted.pt
WEIGHTS_SHA256=09bf9ca4adef37944f4406455b5b81b451c1e67307916e4702da68cda4d3e46d
PY=${PYTHON:-python3.12}
ROOT=../..
LABELS=$ROOT/Resources/Models/coco80.txt
OUT=$ROOT/Resources/Models/yolov9-s.mlpackage

mkdir -p work
[ -x .venv/bin/python ] || "$PY" -m venv .venv
.venv/bin/pip install -q -r requirements.txt

if [ ! -d work/yolov9 ]; then git clone -q "$YOLOV9_REPO" work/yolov9; fi
git -C work/yolov9 fetch -q origin "$YOLOV9_COMMIT" 2>/dev/null || true
git -C work/yolov9 checkout -q "$YOLOV9_COMMIT"

if [ ! -f work/yolov9-s-converted.pt ]; then curl -fsSL -o work/yolov9-s-converted.pt "$WEIGHTS_URL"; fi
echo "$WEIGHTS_SHA256  work/yolov9-s-converted.pt" | shasum -a 256 -c -

rm -rf work/out && .venv/bin/python convert.py --weights work/yolov9-s-converted.pt --repo work/yolov9 \
  --repo-commit "$YOLOV9_COMMIT" --labels "$LABELS" --out work/out/yolov9-s.mlpackage
rm -rf "$OUT" && cp -R work/out/yolov9-s.mlpackage "$OUT"

.venv/bin/python prepare_fixture_images.py --out "$ROOT/Tests/Fixtures/images"
.venv/bin/python reference.py --weights work/yolov9-s-converted.pt --repo work/yolov9 --mlpackage "$OUT" \
  --labels "$LABELS" --images "$ROOT/Tests/Fixtures/images" --out "$ROOT/Tests/Fixtures/yolov9-s_expected.json"

echo; echo "weight.bin SHA-256 (must match CHECKSUMS.md):"
shasum -a 256 "$OUT/Data/com.apple.CoreML/weights/weight.bin"
