#!/bin/zsh
# Builds tools/replay (optimised) and runs it from the repo root. Arguments go to the tool.
# e.g. tools/replay/run.sh --settings samples/replay-settings.json samples/pigeons samples/people
set -euo pipefail
cd "$(dirname "$0")/../.."
xcodegen generate -q >/dev/null
xcodebuild -project NotifyMotion.xcodeproj -scheme replay -configuration Release -derivedDataPath build/replay build -quiet 2>&1 \
  | grep -E " error: " || true
exec build/replay/Build/Products/Release/replay "$@"
