"""FAR/FRR of the phone's face model (MobileFaceNet) on your own photos, to pick MBF_MATCH_THRESHOLD.

Run from the repo root:  .venv/bin/python server/calibrate.py <folder>
<folder> holds one sub-folder of photos per person (at least two people, two photos each).
"""
from __future__ import annotations

import itertools
import os
import sys

import cv2
import numpy as np


def pair_scores(people: dict[str, list[np.ndarray]]) -> tuple[list[float], list[float]]:
    """Cosine similarity of every same-person pair and every different-person pair."""
    labelled = [(name, vec) for name, vecs in people.items() for vec in vecs]
    genuine, impostor = [], []
    for (name_a, a), (name_b, b) in itertools.combinations(labelled, 2):
        (genuine if name_a == name_b else impostor).append(float(a @ b))
    return genuine, impostor


def rates(genuine: list[float], impostor: list[float], thresholds) -> list[tuple[float, float, float]]:
    """(threshold, false accept rate, false reject rate)."""
    return [(t, float(np.mean([s >= t for s in impostor])), float(np.mean([s < t for s in genuine])))
            for t in thresholds]


def main(folder: str) -> None:
    from engine import FaceEngine

    engine = FaceEngine()
    people: dict[str, list[np.ndarray]] = {}
    for person in sorted(os.listdir(folder)):
        directory = os.path.join(folder, person)
        if not os.path.isdir(directory):
            continue
        for filename in sorted(os.listdir(directory)):
            img = cv2.imread(os.path.join(directory, filename))
            vec = None if img is None else engine.embed_mobile(img)
            if vec is None:
                print("skipped (no face):", os.path.join(person, filename))
            else:
                people.setdefault(person, []).append(vec)
    genuine, impostor = pair_scores(people)
    if not genuine or not impostor:
        raise SystemExit("Need at least two people, and two usable photos of at least one of them.")
    print(f"{len(people)} people, {len(genuine)} same-person pairs, {len(impostor)} different-person pairs")
    print("threshold    FAR     FRR")
    for t, far, frr in rates(genuine, impostor, [round(0.20 + 0.02 * i, 2) for i in range(21)]):
        print(f"{t:9.2f} {far:7.2%} {frr:7.2%}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    main(sys.argv[1])
