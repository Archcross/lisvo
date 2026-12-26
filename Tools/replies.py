"""Recheck short utterances between aligned words without supplying ASR with text."""

import json
from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_qwen3_asr import Session

from weak_audio import boost

RATE = 16000
FRAME = 320
TAPER = np.hanning(2 * FRAME)


def evidence(block):
    """Use periodicity and a fresh low-frequency onset to reject sustained word tails.

    The first 300 ms precede the candidate. Only small windows are evaluated.
    """
    frames = np.lib.stride_tricks.sliding_window_view(
        np.pad(block, (160, 480 - len(block) % FRAME)), 640
    )[::FRAME]
    frames = frames - frames.mean(axis=1, keepdims=True)
    level = np.sqrt(np.mean(frames**2, axis=1))
    peak = level[15:].max()
    if peak < 0.0035:
        return False, False, False, False
    corr = np.fft.irfft(abs(np.fft.rfft(frames, 1024)) ** 2, 1024)[:, :201]
    score = corr[:, 40:] / (corr[:, :1] + 1e-12)
    lag = np.argmax(score, axis=1) + 40
    voice = (score.max(axis=1) > 0.52) & (lag > RATE / 340) & (level > 0.0035)
    if np.count_nonzero(voice[15:]) < 2:
        return False, False, False, False
    power = abs(np.fft.rfft(frames * TAPER)) ** 2
    low = power[:, 3:18].sum(axis=1) / (power[:, 3:].sum(axis=1) + 1e-12)
    voiced = np.flatnonzero(voice & (low > 0.67))
    pulse = long_pulse = False
    for group in np.split(voiced, np.flatnonzero(np.diff(voiced) > 2) + 1):
        if len(group) < 8 or group[0] < 13 or np.mean(low[group]) < 0.90:
            continue
        previous = level[group[0] - 6 : group[0]].min()
        if level[group].max() >= 2.82 * previous:
            pulse = True
            long_pulse |= len(group) >= 21
    return (
        pulse,
        long_pulse,
        peak < 0.015,
        np.count_nonzero(voice[15:]) >= 16 and peak > 0.07,
    )


def decode(model, audio, a, b, pad):
    block = audio[max(0, round(a * RATE)) : round(b * RATE)]
    if len(block) < 1600 or np.max(abs(block)) < 1.0e-5:
        return ""
    signal = np.pad(block * (0.85 / np.max(abs(block))), pad).astype(np.float32)
    result = model.transcribe(signal, language="Chinese", max_new_tokens=36)
    mx.synchronize()
    if result.truncated:
        return ""
    return "".join(c for c in result.text.lower() if c.isalnum())


def short_reply(model, audio, a, b, pulse, verify_sequence=False):
    """Accept only a shared acoustic reading, never an inferred reply."""
    first = decode(model, audio, a - 0.035, b + 0.035, (2400, 3200))
    if pulse and first in ("嗯", "嗯哼", "嗯嗯", "嗯嗯嗯"):
        second = decode(model, audio, a + 0.02, b - 0.025, (4000, 6300))
        return first if first == second else ""
    if verify_sequence and pulse and first.startswith("嗯嗯") and len(first) <= 6:
        # The outer cut can also hear the beginning of the next word.
        # Swift must match that suffix before accepting the isolated repetitions.
        inner = decode(model, audio, a + 0.02, b - 0.025, (4000, 6300))
        if inner in ("嗯嗯", "嗯嗯嗯") and first.startswith(inner):
            return (inner, first)
    if verify_sequence and first.startswith("okok") and len(first) <= 6:
        if decode(model, audio, a, b - 0.1, (2400, 3200)) == "okok":
            wide = decode(model, audio, a - 3.1, b + 2.5, (2400, 3200))
            return ("OKOK", wide)
    if first in ("ok", "嗯ok", "ok好"):
        second = decode(model, audio, a + 0.02, b - 0.025, (4000, 6300))
        if second in ("ok", "嗯ok"):
            return "OK"
        if verify_sequence and first == "嗯ok" and b - a >= 0.8:
            if decode(model, audio, a, b - 0.1, (2400, 3200)) == first:
                return "OK"
    return ""


def faint_reply(model, audio, a, b):
    """Check only a quiet, voiced pause; do not amplify a bare vowel into a reply."""
    frames = audio[round(a * RATE):round(b * RATE)]
    frames = frames[:len(frames) // FRAME * FRAME].reshape(-1, FRAME)
    if len(frames) < 16 or frames.dtype.kind != "f":
        return ""
    level = np.sqrt(np.mean(frames**2, axis=1))
    if not 0.004 <= level.max() <= 0.012 or np.count_nonzero(level >= 0.002) < 5:
        return ""
    for left, right in [(0.04, 0.04), (0.07, 0.06), (0.025, 0.085)]:
        start = max(0, round((a - left) * RATE))
        x = boost(audio[start:round((b + right) * RATE)])
        if decode(model, x, 0, len(x) / RATE, (2400, 3200)) != "ok":
            return ""
    return "OK"


def listen(model, audio, a, b, pulse, long_pulse):
    # A longer vocalization can contain multiple consecutive acknowledgements.
    if long_pulse:
        first = decode(model, audio, a - 0.07, b + 0.07, (2400, 3200))
        second = decode(model, audio, a - 0.11, b + 0.13, (3200, 4000))
        if first == second and first in ("嗯嗯", "嗯嗯嗯"):
            return first, ""
    first = decode(model, audio, a - 0.035, b + 0.035, (2400, 3200))
    if pulse and first in ("嗯", "嗯哼", "嗯嗯", "嗯嗯嗯"):
        second = decode(model, audio, a + 0.02, b - 0.025, (4000, 6300))
        if first == second:
            return first, ""
    if first in ("ok", "嗯ok") or b - a >= 0.55:
        trimmed = decode(model, audio, a, b - 0.10, (3200, 4000))
        if trimmed == "ok":
            alt = decode(model, audio, a - 0.06, b - 0.04, (2400, 3200))
            if alt in ("嗯ok", "ok") or (
                first == "ok"
                and decode(model, audio, a + 0.02, b - 0.025, (4000, 6300)) == "ok"
            ):
                return "OK", ""
    # An actual repetition needs the two copies together in a wider decode.
    if (
        2 <= len(first) <= 5
        and len(set(first)) >= 2
        and all("一" <= c <= "鿿" for c in first)
    ):
        context = decode(model, audio, a - 0.8, b + 0.8, (2400, 3200))
        if first + first in context and first == decode(
            model, audio, a + 0.02, b - 0.025, (4000, 6300)
        ):
            return first, context
    return "", ""


def alternate(model, audio, a, b, at_pause, restart, pulse):
    # Shift both edges, not just the padding. A second pass on the same
    # samples is not independent evidence.
    def cut(lo, hi):
        return decode(model, audio, a + lo, b + hi, (2400, 3200))

    if restart:
        x = cut(-0.27, 0.22)
        if 4 <= len(x) <= 7 and x.startswith(("因為", "然後", "所以", "其實", "可是", "就是")):
            if x == cut(-0.36, 0.36):
                return x, x  # Swift checks and removes the matching right anchor.
    first = cut(-0.055, 0.05)
    if first in ("ok", "啊ok", "嗯ok"):
        if cut(0.02, -0.035) == "ok" and cut(-0.035, 0.035) == "ok":
            return "OK", ""
    if at_pause and first == "好" and b - a >= 0.65:
        if cut(0.02, -0.035) == cut(-0.27, 0.22) == "好":
            return "好", "好"
    if pulse and len(first) in (4, 6) and first[:len(first)//2] * 2 == first:
        part = first[:len(first)//2]
        if len(set(part)) > 1 and cut(-0.035, 0.035) == first:
            context = cut(-0.99, 0.90)
            if part * 3 in context:
                return first, context
    return "", ""


def run(samples, model_path, audio_path, plan_path):
    audio = samples(audio_path)
    pending = []
    plan = json.loads(Path(plan_path).read_text())
    for i, w in enumerate(plan):
        a, b = w["start"], w["end"]
        if not (0 <= a < b <= (len(audio) + 1) / RATE and b - a <= 2.401):
            raise ValueError("Invalid gap")
        if a < 0.3 or b - a < 0.30:
            continue
        block = audio[round(a * RATE) - 4800 : round(b * RATE)]
        if block.dtype.kind == "i":
            block = block.astype(np.float32) / 32768
        pulse, long_pulse, quiet, sustained = evidence(block)
        at_pause = w.get("pause", False)
        restart = w.get("restart", False)
        # Only inspect likely vocal onsets or speech at a pause. A quiet
        # but unvoiced gap has quiet=False in evidence().
        focused = w.get("focused", False)
        candidate = pulse or (at_pause and (
            quiet or w["handoff"] or 0.32 <= b - a <= 1.4
        ) and np.max(abs(block[4800:])) > 0.006)
        bridge = w.get("bridge", False)
        if focused and not (candidate or bridge):
            continue
        original = (
            pulse
            or (sustained and b - a > 0.8)
            or (quiet and b - a >= 0.6)
            or w["handoff"]
            and np.max(abs(block[4800:])) > 0.012
        )
        extra = (pulse or restart or (quiet and b - a >= 0.48)
                 or (at_pause and 0.65 <= b - a <= 1.6))
        if bridge or candidate or "boundary" in w or original or (extra and np.max(abs(block[4800:])) > 0.009):
            pending.append((i, a, b, pulse, long_pulse, original, extra, at_pause, restart, candidate))
    if not pending:
        return
    model = Session(model=str(Path(model_path).resolve(strict=True)), dtype=mx.float16)
    for i, a, b, pulse, long_pulse, original, extra, at_pause, restart, candidate in pending:
        focused = plan[i].get("focused", False)
        answer = short_reply(model, audio, a, b, pulse, plan[i].get("sequence", False)) if candidate else ""
        text, context = answer if isinstance(answer, tuple) else (answer, "")
        if not text and at_pause and candidate and not pulse and plan[i].get("sequence", False):
            text = faint_reply(model, audio, a, b)
        if not focused and not text and original:
            text, context = listen(model, audio, a, b, pulse, long_pulse)
        extended = False
        if not focused and not text and extra:
            text, context = alternate(model, audio, a, b, at_pause, restart, pulse)
            extended = bool(text)
        across = None
        boundary = None if focused else plan[i].get("boundary")
        if not text and boundary is not None and a <= boundary <= b and 4.2 <= boundary <= len(audio)/RATE-5.9:
            # No draft or suggested reply is sent. Two distinct windows
            # must independently include the same phrase on both sides.
            across = [decode(model, audio, boundary-left, boundary+right, (2400, 3200))
                      for left, right in ((3, 4), (2.3, 3.6), (4.2, 5.9))]
        bridge = None
        if not text and plan[i].get("bridge", False):
            # A hesitation can obscure the preceding syllables. Check two
            # overlapping cuts without passing in words or suggested answers.
            bridge = [decode(model, audio, a-left, b+right, (2400, 3200))
                      for left, right in ((3.1, 2.5), (2.25, 1.65))]
        print(
            json.dumps(
                {"index": i, "total": len(pending), "text": text, "context": context,
                 "extended": extended, "across": across, "bridge": bridge},
                ensure_ascii=False,
            ),
            flush=True,
        )
