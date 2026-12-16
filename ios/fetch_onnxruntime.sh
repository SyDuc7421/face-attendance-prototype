#!/usr/bin/env bash
# Fetches Microsoft's ONNX Runtime xcframework (iOS + Mac Catalyst) from the official NuGet package.
set -euo pipefail
cd "$(dirname "$0")/FaceCore" && mkdir -p Vendor && cd Vendor
VERSION=1.32.0
SHA256=a9150bc2992cbbb6722070da9910e1ffa989a8bfc67bdd5bb8e745ca755641db
curl -fsSL -o ort.nupkg "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$VERSION/microsoft.ml.onnxruntime.$VERSION.nupkg"
echo "$SHA256  ort.nupkg" | shasum -a 256 -c -
unzip -qo ort.nupkg runtimes/ios/native/onnxruntime.xcframework.zip LICENSE
rm -rf onnxruntime.xcframework
unzip -qo runtimes/ios/native/onnxruntime.xcframework.zip
rm -rf ort.nupkg runtimes
