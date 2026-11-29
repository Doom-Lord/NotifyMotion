#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds and runs the Core ML benchmark (optimised). Example:
#   tools/bench_model/run.sh Resources/Models/yolov9-s.mlpackage tools/convert_model/work/yolov9-s-320.mlpackage --fps 5
set -euo pipefail
here=${0:A:h}
mkdir -p "$here/work"
swiftc -O -o "$here/work/bench" "$here/bench.swift"
exec "$here/work/bench" "$@"
