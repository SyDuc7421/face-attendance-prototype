#!/usr/bin/env bash
# Downloads SCRFD-10G + ArcFace R50 (InsightFace buffalo_l) and the two MiniFASNet ONNX models into ./models
set -euo pipefail
cd "$(dirname "$0")" && mkdir -p models && cd models
curl -L -o buffalo_l.zip https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_l.zip
unzip -o buffalo_l.zip det_10g.onnx w600k_r50.onnx && rm buffalo_l.zip
# small detector + recognizer that also run on the phone
curl -L -o buffalo_sc.zip https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_sc.zip
unzip -o buffalo_sc.zip det_500m.onnx w600k_mbf.onnx && rm buffalo_sc.zip
curl -L -O https://github.com/yakhyo/face-anti-spoofing/releases/download/weights/MiniFASNetV2.onnx
curl -L -O https://github.com/yakhyo/face-anti-spoofing/releases/download/weights/MiniFASNetV1SE.onnx
