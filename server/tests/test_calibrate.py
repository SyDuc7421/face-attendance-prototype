import numpy as np

import calibrate


def test_far_and_frr_per_threshold():
    a, b = np.array([1.0, 0.0]), np.array([0.6, 0.8])      # same person, similarity 0.6
    c = np.array([0.0, 1.0])                                # someone else: 0.0 with a, 0.8 with b
    genuine, impostor = calibrate.pair_scores({"an": [a, b], "binh": [c]})
    assert np.allclose(sorted(genuine), [0.6]) and np.allclose(sorted(impostor), [0.0, 0.8])

    rows = {t: (far, frr) for t, far, frr in calibrate.rates(genuine, impostor, [0.5, 0.7, 0.9])}
    assert rows == {0.5: (0.5, 0.0), 0.7: (0.5, 1.0), 0.9: (0.0, 1.0)}
