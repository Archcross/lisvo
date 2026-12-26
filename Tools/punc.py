"""Offline MLX inference for FunASR CT-Transformer punctuation restoration.

Reads the verified model.onnx + tokens.json directly with numpy and mlx (no onnxruntime or torch).
Input JSON: {"turns": [["这", "个", ...], ...]}
Output: one JSON line per turn with 6-class probabilities [unk, _, ，, 。, ？, 、].
"""

import json
import struct
from pathlib import Path

import mlx.core as mx
import numpy as np

MAX_LEN = 160
OVERLAP = 40
MARGIN = OVERLAP // 2


def _iter_fields(buf):
    i, n = 0, len(buf)
    while i < n:
        tag, shift = 0, 0
        while True:
            b = buf[i]
            i += 1
            tag |= (b & 0x7F) << shift
            if not (b & 0x80):
                break
            shift += 7
        fn, wt = tag >> 3, tag & 7
        if wt == 0:
            val, shift = 0, 0
            while True:
                b = buf[i]
                i += 1
                val |= (b & 0x7F) << shift
                if not (b & 0x80):
                    break
                shift += 7
            yield fn, wt, val
        elif wt == 1:
            yield fn, wt, buf[i : i + 8]
            i += 8
        elif wt == 2:
            ln, shift = 0, 0
            while True:
                b = buf[i]
                i += 1
                ln |= (b & 0x7F) << shift
                if not (b & 0x80):
                    break
                shift += 7
            yield fn, wt, buf[i : i + ln]
            i += ln
        elif wt == 5:
            yield fn, wt, buf[i : i + 4]
            i += 4
        else:
            raise ValueError(f"Unsupported protobuf wire type: {wt}")


def _parse_tensor(buf):
    dims, dt, name, raw = [], 0, "", None
    for fn, wt, val in _iter_fields(buf):
        if fn == 1 and wt == 0:
            dims.append(val)
        elif fn == 1 and wt == 2:
            j, m = 0, len(val)
            while j < m:
                v, sh = 0, 0
                while True:
                    b = val[j]
                    j += 1
                    v |= (b & 0x7F) << sh
                    if not (b & 0x80):
                        break
                    sh += 7
                dims.append(v)
        elif fn == 2:
            dt = val
        elif fn == 8:
            name = bytes(val).decode("utf8")
        elif fn == 9:
            raw = val
    if raw is None:
        raise ValueError(f"Missing raw tensor data for {name}")
    dtype = {1: np.float32, 6: np.int32, 7: np.int64}[dt]
    return name, np.frombuffer(raw, dtype=dtype).reshape(dims)


class CTTransformer:
    def __init__(self, model_dir):
        root = Path(model_dir).resolve(strict=True)
        raw_bytes = (root / "model.onnx").read_bytes()
        buf = memoryview(raw_bytes)
        graph_buf = next(val for fn, _, val in _iter_fields(buf) if fn == 7)
        weights = dict(_parse_tensor(val) for fn, _, val in _iter_fields(graph_buf) if fn == 5)
        tokens = json.loads((root / "tokens.json").read_text(encoding="utf8"))
        self.token2id = {t: i for i, t in enumerate(tokens)}
        self.unk_id = self.token2id["<unk>"]
        # Keep the 272k x 256 embedding table on CPU memory; only the 4-layer SANM encoder runs on MLX.
        self._raw = raw_bytes
        self.embed = weights["embed.weight"]
        prefixes = [
            ("encoder.model.encoders0.0", "onnx::MatMul_732", "onnx::MatMul_745", "onnx::MatMul_746", "onnx::MatMul_747"),
            ("encoder.model.encoders.0", "onnx::MatMul_748", "onnx::MatMul_761", "onnx::MatMul_762", "onnx::MatMul_763"),
            ("encoder.model.encoders.1", "onnx::MatMul_764", "onnx::MatMul_777", "onnx::MatMul_778", "onnx::MatMul_779"),
            ("encoder.model.encoders.2", "onnx::MatMul_780", "onnx::MatMul_793", "onnx::MatMul_794", "onnx::MatMul_795"),
        ]
        self.blocks = [
            {
                "n1_w": mx.array(weights[f"{p}.norm1.weight"]),
                "n1_b": mx.array(weights[f"{p}.norm1.bias"]),
                "qkv_w": mx.array(weights[wq]),
                "qkv_b": mx.array(weights[f"{p}.self_attn.linear_q_k_v.bias"]),
                "fsmn_w": mx.array(np.swapaxes(weights[f"{p}.self_attn.fsmn_block.weight"], 1, 2)),
                "out_w": mx.array(weights[wo]),
                "out_b": mx.array(weights[f"{p}.self_attn.linear_out.bias"]),
                "n2_w": mx.array(weights[f"{p}.norm2.weight"]),
                "n2_b": mx.array(weights[f"{p}.norm2.bias"]),
                "ff1_w": mx.array(weights[w1]),
                "ff1_b": mx.array(weights[f"{p}.feed_forward.w_1.bias"]),
                "ff2_w": mx.array(weights[w2]),
                "ff2_b": mx.array(weights[f"{p}.feed_forward.w_2.bias"]),
            }
            for p, wq, wo, w1, w2 in prefixes
        ]
        self.after_w = mx.array(weights["encoder.model.after_norm.weight"])
        self.after_b = mx.array(weights["encoder.model.after_norm.bias"])
        self.dec_w = mx.array(weights["onnx::MatMul_796"])
        self.dec_b = mx.array(weights["decoder.bias"])
        self._div = np.exp(-np.arange(0, 128, dtype=np.float32) * (9.2103405 / 127.0))[None, :]

    def _forward(self, ids):
        t = len(ids)
        x = mx.array(self.embed[ids]) * 16.0
        pos = np.arange(1, t + 1, dtype=np.float32)[:, None]
        ang = pos * self._div
        x = x + mx.array(np.concatenate([np.sin(ang), np.cos(ang)], axis=-1))
        for b in self.blocks:
            h = mx.fast.layer_norm(x, b["n1_w"], b["n1_b"], 1e-12)
            q, k, v = mx.split(h @ b["qkv_w"] + b["qkv_b"], 3, axis=-1)
            fsmn = mx.conv1d(v[None, :, :], b["fsmn_w"], padding=5, groups=256)[0] + v
            qh = q.reshape(t, 8, 32).transpose(1, 0, 2) * 0.1767766922712326
            kh = k.reshape(t, 8, 32).transpose(1, 2, 0)
            vh = v.reshape(t, 8, 32).transpose(1, 0, 2)
            attn = (mx.softmax(qh @ kh, axis=-1) @ vh).transpose(1, 0, 2).reshape(t, 256)
            x = x + (attn @ b["out_w"] + b["out_b"]) + fsmn
            h2 = mx.fast.layer_norm(x, b["n2_w"], b["n2_b"], 1e-12)
            x = x + (mx.maximum(h2 @ b["ff1_w"] + b["ff1_b"], 0) @ b["ff2_w"] + b["ff2_b"])
        logits = mx.fast.layer_norm(x, self.after_w, self.after_b, 1e-12) @ self.dec_w + self.dec_b
        probs = mx.softmax(logits, axis=-1)
        mx.eval(probs)
        return np.array(probs, dtype=np.float32)

    def predict(self, tokens):
        n = len(tokens)
        if n == 0:
            return []
        ids = np.array([self.token2id.get(t, self.unk_id) for t in tokens], dtype=np.int32)
        if n <= MAX_LEN:
            probs = self._forward(ids)
        else:
            probs = np.zeros((n, 6), dtype=np.float32)
            step = MAX_LEN - OVERLAP
            start = 0
            while start < n:
                end = min(n, start + MAX_LEN)
                p = self._forward(ids[start:end])
                keep_l = 0 if start == 0 else MARGIN
                keep_r = (end - start) if end == n else (end - start - MARGIN)
                probs[start + keep_l : start + keep_r] = p[keep_l:keep_r]
                if end == n:
                    break
                start += step
        return [[round(float(v), 4) for v in row] for row in probs]


def run(model_dir, plan_path):
    with open(plan_path, encoding="utf8") as f:
        plan = json.load(f)
    turns = plan.get("turns")
    if not isinstance(turns, list):
        raise ValueError("Invalid punctuation plan")
    model = CTTransformer(model_dir)
    for index, tokens in enumerate(turns):
        if not isinstance(tokens, list) or not all(isinstance(t, str) for t in tokens):
            raise ValueError("Invalid token list")
        probs = model.predict(tokens)
        print(json.dumps({"index": index, "probs": probs}, separators=(",", ":")), flush=True)
