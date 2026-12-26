"""Prepare the pinned ONNX weights for the offline preview. Run at build time only."""

import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import onnx
from onnx import numpy_helper as nh


def export(path, destination):
    with open(path, "rb") as source:
        if (
            hashlib.file_digest(source, "sha256").hexdigest()
            != "4eee2e8b4bbff1f2af598755a9743b177f5852743abf3b7c0e807948df59e7ff"
        ):
            raise ValueError("Unexpected weights")
    graph = onnx.load(str(path), load_external_data=False).graph
    weights = {w.name: nh.to_array(w) for w in graph.initializer}
    constants = {}
    nodes = []
    for node in graph.node:
        attrs = {a.name: onnx.helper.get_attribute_value(a) for a in node.attribute}
        if node.op_type == "Constant":
            x = nh.to_array(attrs["value"])
            constants[node.output[0]] = [str(x.dtype), x.tolist()]
            continue
        if node.op_type == "ConstantOfShape":
            attrs["value"] = int(nh.to_array(attrs["value"]).item())
        attrs = {k: v.decode() if isinstance(v, bytes) else v for k, v in attrs.items()}
        nodes.append((node.op_type, list(node.input), list(node.output), attrs))
    metadata = json.dumps(
        [constants, nodes, graph.output[0].name], separators=(",", ":")
    ).encode()
    with Path(destination).open("xb") as f:
        np.savez(f, metadata=np.frombuffer(metadata, np.uint8), **weights)


if __name__ == "__main__":
    export(*sys.argv[1:])
