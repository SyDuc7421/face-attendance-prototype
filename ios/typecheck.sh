#!/usr/bin/env bash
# Type-checks the app sources against the Mac Catalyst build of FaceCore (no Xcode project or simulator needed).
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")"
./test.sh >/dev/null
build=FaceCore/.build/xcode/Build/Products/Debug-maccatalyst
sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -typecheck -parse-as-library -swift-version 5 -target arm64-apple-ios16.0-macabi -sdk "$sdk" \
  -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$build" \
  -Xcc -fmodule-map-file="$(find FaceCore/.build/xcode/Build/Intermediates.noindex -name OrtShim.modulemap | head -1)" \
  -Xcc -IFaceCore/Sources/OrtShim/include App/Sources/*.swift
echo "typecheck ok"
