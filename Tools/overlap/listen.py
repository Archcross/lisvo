"""Decode both unordered tracks and, independently, the active speech near the overlap."""

import mlx.core as mx
import numpy as np

from .separate import RATE
from weak_audio import boost


def events(voices, window):
    """Find bursts sustained at least 100 ms in the overlapping region."""
    start = window["start"]
    left = window["left"] - start
    right = window["right"] - start
    size = 320
    blocks = voices[:, : voices.shape[-1] // size * size].reshape(2, -1, size)
    energy = np.mean(blocks**2, axis=2)
    floor = max(1e-9, np.max(energy) * 0.001)
    for k, levels in enumerate(energy):
        valid = (levels > floor) & (levels > energy[1 - k] * 0.005)
        on = np.flatnonzero(valid)
        groups = []
        for g in np.split(on, np.flatnonzero(np.diff(on) > 10) + 1):
            if len(g) < 4:
                continue
            a, b = float(g[0] / 50), float((g[-1] + 1) / 50)
            if a <= right + 0.1 and b >= left - 0.1:
                groups.append((a, b))
        if not groups:
            continue
        a, b = groups[0][0], groups[-1][1]
        if b - a < 0.10:
            continue
        yield k, a, b


def recognize(model, signal):
    peak = np.max(np.abs(signal))
    if peak < 1e-4:
        return ""
    block = np.asarray(signal * (0.85 / peak), dtype=np.float32)
    response = model.transcribe(block, language="Chinese", max_new_tokens=80)
    mx.synchronize()
    return "" if response.truncated else response.text.strip()


def decode(model, voices, window):
    if voices.shape[-1] < 320:
        return []
    active = list(events(voices, window))
    tracks = []
    if len(active) == 2:
        for k, a, b in active:
            x = voices[k]
            text = recognize(model, x)
            excerpt = x[max(0, round((a - 0.08) * RATE)) : round((b + 0.08) * RATE)]
            trimmed = recognize(model, np.pad(excerpt, (2400, 3200)))
            # Use a different cut for the quieter track. Only recheck
            # otherwise unconfirmed phrases, to bound the extra inference.
            enhanced = confirmation = ""
            if window.get("probability", 0) >= 0.55:
                def replay(left, right, pad):
                    section = x[max(0, round((a-left)*RATE)):round((b+right)*RATE)]
                    return recognize(model, np.pad(boost(section), pad))

                enhanced = replay(0.13, 0.13, (3200, 4400))
                candidate = "".join(c for c in enhanced.lower() if c.isalnum())
                if 3 <= len(candidate) <= 8 and b - a <= 1.7:
                    confirmation = replay(0.18, 0.20, (2400, 4000))
            tracks.append(
                {
                    "k": k,
                    "a": a + window["start"],
                    "b": b + window["start"],
                    "text": text,
                    "trim": trimmed,
                    "enhanced": enhanced,
                    "confirmation": confirmation,
                }
            )
    return tracks
