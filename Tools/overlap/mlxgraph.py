"""MLX executor for the verified MossFormer2 SS 16K export only.
Not a general ONNX runtime. The convolution, normalization, and attention
operators below implement the subset required by this specific graph.
"""

import json

import mlx.core as m
import numpy as np


def array(x):
    if isinstance(x, m.array):
        return x
    return m.array(np.asarray(x))


def apply(k, v, d):
    x = v[0] if v else None
    use = any(isinstance(a, m.array) for a in v)
    op = m if use else np
    if k == "Shape":
        return np.array(x.shape, dtype=np.int64)
    if k == "Gather":
        return op.take(x, array(v[1]) if use else v[1], axis=d["axis"])
    if k == "ConstantOfShape":
        return np.full(tuple(x), int(d["value"]), dtype=np.int64)
    if k == "Reshape":
        return x.reshape(
            tuple(dim or x.shape[i] for i, dim in enumerate(v[1].tolist()))
        )
    if k == "Slice":
        s = [slice(None)] * x.ndim
        for a, b, c, e in zip(
            v[1], v[2], v[3], v[4] if len(v) > 4 else [1] * len(v[1])
        ):
            s[int(c)] = slice(
                max(-2147483647, min(int(a), 2147483647)),
                max(-2147483647, min(int(b), 2147483647)),
                int(e),
            )
        return x[tuple(s)]
    if k == "Cast":
        return x.astype(op.float32 if d["to"] == 1 else op.int64)
    if k == "Concat":
        return op.concatenate([array(a) for a in v] if use else v, axis=d["axis"])
    if k == "Unsqueeze":
        return op.expand_dims(x, axis=int(v[1][0]))
    if k == "Squeeze":
        return op.squeeze(x, axis=int(v[1][0])) if len(v) > 1 else op.squeeze(x)
    if k == "Transpose":
        return op.transpose(x, tuple(d["perm"]))
    if k == "Range":
        return np.arange(*[a.item() for a in v], dtype=x.dtype)
    if k == "Split":
        return m.split(x, np.cumsum(v[1])[:-1].tolist(), axis=d["axis"])
    if k == "Expand":
        return op.broadcast_to(x, tuple(np.maximum(np.array(x.shape), v[1]).tolist()))
    if k == "Pad":
        pads = np.asarray(v[1]).reshape(2, -1).T.tolist()
        x = x[tuple(slice(max(0, -l), r if r < 0 else None) for l, r in pads)]
        return op.pad(x, [(max(0, l), max(0, r)) for l, r in pads])
    if k == "Where":
        return op.where(*v)
    if k == "Equal":
        return op.equal(*v)
    if k == "Sin":
        return op.sin(x)
    if k == "Cos":
        return op.cos(x)
    if k == "Neg":
        return -x
    if k == "Clip":
        return m.maximum(x, float(v[1].item()))
    if k == "ReduceL2":
        return m.sqrt(m.sum(x * x, axis=-1, keepdims=True))
    if k == "Sigmoid":
        return m.sigmoid(x)
    if k == "Tanh":
        return m.tanh(x)
    if k == "Relu":
        return m.maximum(x, 0)
    if k == "LayerNormalization":
        return m.fast.layer_norm(x, v[1], v[2], d["epsilon"])
    if k == "InstanceNormalization":
        shape = x.shape
        z = x.reshape(shape[0], shape[1], -1)
        return (
            m.fast.layer_norm(z, None, None, d["epsilon"]) * array(v[1])[None, :, None]
            + array(v[2])[None, :, None]
        ).reshape(shape)
    if k == "ConvTranspose":
        w = m.transpose(v[1], (1, 2, 0))
        return m.swapaxes(m.conv_transpose1d(m.swapaxes(x, 1, 2), w, stride=8), 1, 2)
    if k == "Conv":
        group = d["group"]
        size = d["kernel_shape"]
        if len(size) == 1:
            w = m.swapaxes(v[1], 1, 2)
            y = m.swapaxes(x, 1, 2)
            if size[0] == 1:
                y = y @ v[1][:, :, 0].T
            else:
                y = m.conv1d(
                    y, w, stride=d["strides"][0], padding=d["pads"][0], groups=group
                )
            if len(v) > 2:
                y = y + v[2]
            return m.swapaxes(y, 1, 2)
        w = m.transpose(v[1], (0, 2, 3, 1))
        y = m.conv2d(
            m.transpose(x, (0, 2, 3, 1)),
            w,
            dilation=tuple(d["dilations"]),
            groups=group,
        )
        return m.transpose(y, (0, 3, 1, 2))
    if use:
        x, y = array(x), array(v[1])
    else:
        y = v[1]
    if k == "PRelu":
        return m.where(x > 0, x, x * y)
    if k == "Add":
        return x + y
    if k == "Mul":
        return x * y
    if k == "Div":
        return x / y if use or x.dtype.kind == "f" else np.trunc(x / y).astype(x.dtype)
    if k == "Pow":
        return x**y
    if k == "MatMul":
        return x @ y
    if k == "Einsum":
        eq = d["equation"].replace(" ", "")
        if eq == "...,f->...f":
            return x[..., None] * y
        if eq == "...d,hd->...hd":
            return x[..., None, :] * y
        if eq == "...id,...jd->...ij":
            return x @ m.swapaxes(y, -1, -2)
        if eq == "...ij,...jd->...id":
            return x @ y
        if eq == "bgnd,bgne->bde":
            return x.reshape(-1, x.shape[-1]).T[None] @ y.reshape(1, -1, y.shape[-1])
        if eq == "bgnd,bde->bgne":
            return x @ y[0]
        return m.einsum(eq, x, y)
    raise ValueError(k)


class Graph:
    def __init__(self, path):
        with np.load(path, allow_pickle=False) as f:
            constants, self.nodes, self.output = json.loads(f["metadata"].tobytes())
            self.a = {k: m.array(f[k]) for k in f.files if k != "metadata"}
        self.a.update(
            {k: np.asarray(vals, dtype=dtype) for k, (dtype, vals) in constants.items()}
        )
        self.a[""] = None
        self.use = {
            key: i for i, (_, names, _, _) in enumerate(self.nodes) for key in names
        }

    def run(self, x):
        a = self.a.copy()
        a["mix"] = m.array(x[None])
        for i, (k, names, o, d) in enumerate(self.nodes):
            v = [a[key] for key in names]
            r = apply(k, v, d)
            if len(o) == 1:
                a[o[0]] = r
            else:
                a.update(zip(o, r))
            for key in set(names):
                if self.use[key] == i:
                    del a[key]
        return np.array(a[self.output][0])
