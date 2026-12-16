"""Reference results for ios/FaceCore's parity test. Reads ios/fixtures/faces/*.png, CPU only.

Run from the repo root:  .venv/bin/python server/export_fixtures.py
"""
import glob
import json
import os

import cv2
import onnxruntime as ort

ort.get_available_providers = lambda: ["CPUExecutionProvider"]     # deterministic reference
import engine  # noqa: E402

FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ios", "fixtures")


def main() -> None:
    detector = engine.SCRFD("det_500m.onnx")
    recognizer = engine.ArcFace("w600k_mbf.onnx", least_squares=True)
    liveness = engine.Liveness()
    out = []
    for path in sorted(glob.glob(os.path.join(FIXTURES, "faces", "*.png"))):
        img = cv2.imread(path)
        faces = detector.detect(img)
        if not faces:
            print("no face, skipped:", path)
            continue
        face = max(faces, key=lambda f: f.area)
        out.append({"file": os.path.basename(path), "bbox": face.bbox.tolist(), "kps": face.kps.tolist(),
                    "embedding": recognizer.embed(img, face.kps).tolist(), "liveness": liveness.score(img, face)})
    with open(os.path.join(FIXTURES, "expected.json"), "w") as f:
        json.dump(out, f)
    print(f"wrote {len(out)} references")


if __name__ == "__main__":
    main()
