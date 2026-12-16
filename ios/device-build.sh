#!/usr/bin/env bash
# Compiles and LINKS the app sources + FaceCore for a real iPhone (arm64), unsigned, without xcodegen.
# Mac Catalyst tests use a different ONNX Runtime slice, so they cannot catch device link errors.
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")"
work=FaceCore/.build/device-check
rm -rf "$work/Sources" && mkdir -p "$work/Sources"
cp App/Sources/*.swift "$work/Sources/"
cat > "$work/Package.swift" <<'P'
// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "DeviceCheck",
    platforms: [.iOS(.v16)],
    dependencies: [.package(path: "../..")],
    targets: [.executableTarget(name: "DeviceCheck",
                                dependencies: [.product(name: "FaceCore", package: "FaceCore")],
                                path: "Sources")]
)
P
cd "$work"
xcodebuild build -scheme DeviceCheck -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO -quiet
echo "device build ok"
