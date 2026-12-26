"""Offline, single-job MLX worker. Input is AudioNormalizer's 16 kHz float WAV."""
import json
import os
from pathlib import Path
import struct
import sys

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"

import mlx.core as mx
import numpy as np
from mlx_qwen3_asr import Session

RATE = 16000


def samples(path):
    # AVAudioFile may insert extra RIFF chunks before the audio.
    with open(path, "rb") as f:
        header = f.read(12)
        if header[:4] != b"RIFF" or header[8:] != b"WAVE":
            raise ValueError("WAV required")
        dtype = None
        while True:
            name, size = struct.unpack("<4sI", f.read(8))
            if name == b"fmt ":
                fmt, channels, rate, _, _, bits = struct.unpack("<HHIIHH", f.read(16))
                if fmt == 65534 and size >= 40:
                    f.seek(8, 1)
                    fmt = int.from_bytes(f.read(2), "little")
                    size -= 10
                if rate != RATE or channels != 1:
                    raise ValueError("mono 16 kHz required")
                dtype = {(3, 32): "<f4", (1, 16): "<i2"}[fmt, bits]
                size -= 16
            if name == b"data" and dtype:
                return np.memmap(path, dtype=dtype, mode="r", offset=f.tell(),
                                 shape=(size // np.dtype(dtype).itemsize,))
            f.seek(size + size % 2, 1)


def regions(a):
    # Search +/- 1.9 s for a quiet 200 ms boundary. No overlap or discarded tails.
    count = max(1, round(len(a) / RATE / 24))
    start = 0
    for i in range(1, count):
        mid = round(i * (len(a) // 320) / count)
        energy = np.mean(a[(mid-100)*320:(mid+101)*320].reshape(-1, 320).astype(float)**2, axis=1)
        end = (mid - 95 + int(np.argmin(np.convolve(energy, np.ones(10), "valid")))) * 320
        yield start, end
        start = end
    yield start, len(a)


def main(model, audio, plan=None):
    a = samples(audio)
    session = Session(model=str(Path(model).resolve(strict=True)), dtype=mx.float16)

    def recognize(start, end, term="", vocabulary=""):
        block = a[start:end].astype(np.float32)
        if a.dtype.kind == "i":
            block /= 32768
        text = ""
        if np.max(np.abs(block)) > 1e-5:
            # Only the dedicated vocabulary pass receives a recording-local term.
            if term:
                block = np.pad(block * (0.86 / np.max(np.abs(block))), (2400, 3200))
            result = session.transcribe(block, language="Chinese", context=term or vocabulary)
            if result.truncated and plan is not None:
                # One response per request. A partial decode is not a vote.
                print(json.dumps(dict(start=start / RATE, end=end / RATE, text="")), flush=True)
                return
            if result.truncated:
                if end - start < 4 * RATE:
                    raise RuntimeError("truncated")
                middle = (start + end) // 2
                recognize(start, middle)
                recognize(middle, end)
                return
            text = result.text.strip()
        print(json.dumps(dict(start=start / RATE, end=end / RATE, text=text)), flush=True)

    if plan is not None:
        with open(plan, encoding="utf8") as f:
            for item in json.load(f):
                start, end = round(item["start"] * RATE), round(item["end"] * RATE)
                if not (0 <= start < end <= len(a)
                        and end - start <= (40 if item.get("vocabulary") else 14) * RATE):
                    raise ValueError("Invalid review interval")
                vocabulary = item.get("vocabulary") or ""
                if not isinstance(vocabulary, str) or len(vocabulary) > 1200:
                    raise ValueError("Invalid vocabulary")
                term = item.get("term") or ""
                if term and not (isinstance(term, str) and 4 <= len(term) <= 20
                                 and term.isascii() and term.isalpha()):
                    raise ValueError("Invalid review term")
                recognize(start, end, term, vocabulary)
        return
    for start, end in regions(a):
        recognize(start, end)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--replies"]:
        from replies import run
        run(samples, *sys.argv[2:])
    elif sys.argv[1:2] == ["--overlap"]:
        from overlap.worker import run
        run(samples, *sys.argv[2:])
    elif sys.argv[1:2] == ["--punct"]:
        from punc import run
        run(*sys.argv[2:])
    else:
        main(*sys.argv[1:])
