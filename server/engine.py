"""Face engine: SCRFD-10G (detect) + ArcFace R50 (recognize) + MiniFASNet (liveness).

All models run through onnxruntime, no insightface package needed.
"""
from __future__ import annotations

import os
from dataclasses import dataclass

import cv2
import numpy as np
import onnxruntime as ort

MODEL_DIR = os.environ.get(
    "MODEL_DIR", os.path.join(os.path.dirname(__file__), "..", "models")
)

ARCFACE_DST = np.array(
    [[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
     [41.5493, 92.3655], [70.7299, 92.2041]], dtype=np.float32)


def _session(name: str) -> ort.InferenceSession:
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = int(os.environ.get("ORT_THREADS", "4"))
    # Preference order: CUDA (NVIDIA) -> CoreML (Apple Silicon / macOS) -> CPU.
    providers = [p for p in ("CUDAExecutionProvider", "CoreMLExecutionProvider", "CPUExecutionProvider")
                 if p in ort.get_available_providers()]
    return ort.InferenceSession(os.path.join(MODEL_DIR, name), opts, providers=providers)


@dataclass
class Face:
    bbox: np.ndarray       # x1, y1, x2, y2 (original image coords)
    score: float
    kps: np.ndarray        # 5x2

    @property
    def area(self) -> float:
        return float((self.bbox[2] - self.bbox[0]) * (self.bbox[3] - self.bbox[1]))

    @property
    def size(self) -> float:
        return float(min(self.bbox[2] - self.bbox[0], self.bbox[3] - self.bbox[1]))


class SCRFD:
    STRIDES = (8, 16, 32)
    NUM_ANCHORS = 2

    def __init__(self, path="det_10g.onnx", size=640, thr=0.5, nms=0.4):
        self.sess = _session(path)
        self.inp = self.sess.get_inputs()[0].name
        self.size, self.thr, self.nms = size, thr, nms
        self._centers: dict[int, np.ndarray] = {}

    def _anchor_centers(self, stride: int) -> np.ndarray:
        if stride not in self._centers:
            n = self.size // stride
            c = np.stack(np.mgrid[:n, :n][::-1], axis=-1).astype(np.float32)
            c = (c * stride).reshape(-1, 2)
            self._centers[stride] = np.repeat(c, self.NUM_ANCHORS, axis=0)
        return self._centers[stride]

    def detect(self, img: np.ndarray) -> list[Face]:
        h, w = img.shape[:2]
        r = min(self.size / h, self.size / w)
        nw, nh = int(round(w * r)), int(round(h * r))
        canvas = np.zeros((self.size, self.size, 3), np.uint8)
        canvas[:nh, :nw] = cv2.resize(img, (nw, nh))
        blob = cv2.dnn.blobFromImage(canvas, 1 / 128.0, (self.size, self.size),
                                     (127.5, 127.5, 127.5), swapRB=True)
        out = self.sess.run(None, {self.inp: blob})

        scores, boxes, kpss = [], [], []
        for i, s in enumerate(self.STRIDES):
            sc = out[i][:, 0]
            keep = np.where(sc >= self.thr)[0]
            if keep.size == 0:
                continue
            ctr = self._anchor_centers(s)[keep]
            bb = out[i + 3][keep] * s
            kp = out[i + 6][keep] * s
            boxes.append(np.stack([ctr[:, 0] - bb[:, 0], ctr[:, 1] - bb[:, 1],
                                   ctr[:, 0] + bb[:, 2], ctr[:, 1] + bb[:, 3]], 1))
            kpss.append((kp.reshape(-1, 5, 2) + ctr[:, None, :]))
            scores.append(sc[keep])
        if not scores:
            return []
        scores = np.concatenate(scores)
        boxes = np.concatenate(boxes) / r
        kpss = np.concatenate(kpss) / r
        order = scores.argsort()[::-1]
        keep = self._nms(boxes[order], scores[order])
        idx = order[keep]
        return [Face(boxes[i], float(scores[i]), kpss[i]) for i in idx]

    def _nms(self, b: np.ndarray, s: np.ndarray) -> list[int]:
        x1, y1, x2, y2 = b.T
        areas = (x2 - x1 + 1) * (y2 - y1 + 1)
        order, keep = np.arange(len(b)), []
        while order.size:
            i = order[0]
            keep.append(i)
            xx1 = np.maximum(x1[i], x1[order[1:]]); yy1 = np.maximum(y1[i], y1[order[1:]])
            xx2 = np.minimum(x2[i], x2[order[1:]]); yy2 = np.minimum(y2[i], y2[order[1:]])
            inter = np.maximum(0, xx2 - xx1 + 1) * np.maximum(0, yy2 - yy1 + 1)
            iou = inter / (areas[i] + areas[order[1:]] - inter)
            order = order[1:][iou <= self.nms]
        return keep


def _least_squares_similarity(src: np.ndarray, dst: np.ndarray) -> np.ndarray:
    """2x3 similarity transform fitting all points (Umeyama); ios/FaceCore's Aligner does the same."""
    src, dst = src.astype(np.float64), dst.astype(np.float64)
    ms, md = src.mean(0), dst.mean(0)
    p, q = src - ms, dst - md
    norm = (p ** 2).sum()
    a = (p * q).sum() / norm
    b = (p[:, 0] * q[:, 1] - p[:, 1] * q[:, 0]).sum() / norm
    rot = np.array([[a, -b], [b, a]])
    return np.hstack([rot, (md - rot @ ms)[:, None]])


class ArcFace:
    def __init__(self, path="w600k_r50.onnx", least_squares=False):
        self.least_squares = least_squares
        self.sess = _session(path)
        self.inp = self.sess.get_inputs()[0].name

    def align(self, img: np.ndarray, kps: np.ndarray) -> np.ndarray:
        if self.least_squares:
            m = _least_squares_similarity(kps, ARCFACE_DST)
        else:
            m, _ = cv2.estimateAffinePartial2D(kps.astype(np.float32), ARCFACE_DST, method=cv2.LMEDS)
        return cv2.warpAffine(img, m, (112, 112), borderValue=0.0)

    def embed(self, img: np.ndarray, kps: np.ndarray) -> np.ndarray:
        aimg = self.align(img, kps)
        blob = cv2.dnn.blobFromImage(aimg, 1 / 127.5, (112, 112), (127.5,) * 3, swapRB=True)
        v = self.sess.run(None, {self.inp: blob})[0][0]
        return (v / np.linalg.norm(v)).astype(np.float32)


class Liveness:
    """MiniFASNetV2 (crop x2.7) + MiniFASNetV1SE (crop x4.0), as in Silent-Face-Anti-Spoofing.
    Class order of the 3 logits: 0 = spoof (print), 1 = REAL, 2 = spoof (replay/screen)."""

    def __init__(self):
        self.models = [(_session("MiniFASNetV2.onnx"), 2.7),
                       (_session("MiniFASNetV1SE.onnx"), 4.0)]

    @staticmethod
    def _crop(img: np.ndarray, face: Face, scale: float) -> np.ndarray:
        sh, sw = img.shape[:2]
        x, y = face.bbox[0], face.bbox[1]
        w, h = face.bbox[2] - x, face.bbox[3] - y
        scale = min((sh - 1) / h, (sw - 1) / w, scale)
        nw, nh = w * scale, h * scale
        cx, cy = x + w / 2, y + h / 2
        l, t, rr, b = cx - nw / 2, cy - nh / 2, cx + nw / 2, cy + nh / 2
        if l < 0: rr -= l; l = 0
        if t < 0: b -= t; t = 0
        if rr > sw - 1: l -= rr - (sw - 1); rr = sw - 1
        if b > sh - 1: t -= b - (sh - 1); b = sh - 1
        crop = img[int(t):int(b) + 1, int(l):int(rr) + 1]
        return cv2.resize(crop, (80, 80))

    def score(self, img: np.ndarray, face: Face) -> float:
        """Return P(real) in [0, 1]."""
        probs = np.zeros(3, np.float64)
        for sess, scale in self.models:
            x = self._crop(img, face, scale).astype(np.float32).transpose(2, 0, 1)[None]  # BGR, 0..255
            logits = sess.run(None, {sess.get_inputs()[0].name: x})[0][0].astype(np.float64)
            e = np.exp(logits - logits.max())
            probs += e / e.sum()
        return float(probs[1] / len(self.models))


class FaceEngine:
    def __init__(self):
        self.detector = SCRFD()
        self.recognizer = ArcFace()
        self.liveness = Liveness()
        # same small models the phone runs, so phone and server templates line up
        self.mobile_detector = SCRFD("det_500m.onnx")
        self.mobile_recognizer = ArcFace("w600k_mbf.onnx", least_squares=True)

    def embed_mobile(self, img: np.ndarray) -> np.ndarray | None:
        faces = self.mobile_detector.detect(img)
        if not faces:
            return None
        return self.mobile_recognizer.embed(img, max(faces, key=lambda f: f.area).kps)

    def largest_face(self, img: np.ndarray) -> tuple[Face | None, int]:
        faces = self.detector.detect(img)
        if not faces:
            return None, 0
        return max(faces, key=lambda f: f.area), len(faces)
