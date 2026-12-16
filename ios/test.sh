#!/usr/bin/env bash
# FaceCore tests, run natively on this Mac through Mac Catalyst (no simulator needed).
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")/FaceCore"
xcodebuild test -scheme FaceCore -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath .build/xcode -quiet "$@"
