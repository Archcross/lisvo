"""Offline two-speaker separation for normalized Lisvo audio, one pair per overlap."""

import hashlib

import numpy as np

from .mlxgraph import Graph

RATE = 16000
CHECKSUM = "d35a8b16090c985ed7152fb3ac68a229bd258fd8db45e399e7469b0bf47caeb8"


def detect(scores, threshold=0.5):
    # 120 ms smoothing, bridge gaps up to 160 ms; ignore isolated activations.
    if len(scores) < 8:
        return []
    avg = np.convolve(scores, np.ones(6) / 6, mode="same")
    indices = np.flatnonzero(avg >= threshold)
    spans = []
    for block in np.split(indices, np.flatnonzero(np.diff(indices) > 9) + 1):
        if len(block) < 8:
            continue
        first, last = int(block[0]), int(block[-1]) + 1
        for left in range(first, last, 200):
            right = min(left + 200, last)
            spans.append((left / 50, right / 50, float(max(avg[left:right]))))
    return spans


class Separator:
    def __init__(self, path):
        with open(path, "rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != CHECKSUM:
                raise ValueError("Unexpected MossFormer2 weights")
        self.model = Graph(path)

    def split(self, audio, left, right):
        # This export accepts 2048*k + 8 samples. The two outputs are unordered.
        n = (24 if right - left <= 1.5 else 48) * 2048 + 8
        start = max(0, min(len(audio) - n, round((left + right) * RATE / 2) - n // 2))
        x = np.zeros(n, dtype=np.float32)
        part = audio[start : start + n]
        x[: len(part)] = part
        scale = 0.08 / max(1e-5, np.std(x))
        y = self.model.run((x * scale).astype(np.float32))
        if y.shape != (2, n) or not np.isfinite(y).all():
            raise ValueError("Invalid separation result")
        return start / RATE, (y[:, : len(part)] / scale).astype(np.float32)
