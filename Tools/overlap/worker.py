"""Process one overlap at a time. Only timing and recognition results leave memory."""

import json
from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_qwen3_asr import Session

from .listen import decode
from .separate import Separator, detect


def run(samples, model_path, audio_path, score_path, weights):
    audio = samples(audio_path)
    scores = np.fromfile(score_path, dtype="<f4")
    if len(scores) != (len(audio) + 319) // 320 or not np.isfinite(scores).all():
        raise ValueError("Inconsistent audio or score data")
    spans = detect(scores)
    if not spans:
        return
    engine = Separator(weights)
    model = Session(model=str(Path(model_path).resolve(strict=True)), dtype=mx.float16)
    for i, (a, b, p) in enumerate(spans):
        start, voices = engine.split(audio, a, b)
        window = {
            "i": i,
            "total": len(spans),
            "start": start,
            "left": a,
            "right": b,
            "probability": p,
        }
        window["tracks"] = decode(model, voices, window)
        print(json.dumps(window, ensure_ascii=False), flush=True)
