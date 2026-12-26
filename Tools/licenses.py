"""Collect the runtime license notices alongside the frozen MLX executable."""
from importlib.metadata import distribution
from pathlib import Path
import shutil
import sys

dest = Path(sys.argv[1])
dest.mkdir(parents=True, exist_ok=True)
sources = []
for pin in Path("Tools/requirements.txt").read_text().splitlines():
    name, version = pin.split("==")
    dist = distribution(name)
    files = [p for p in dist.files if any(p.name.upper().startswith(prefix)
             for prefix in ("LICENSE", "LICENCE", "COPYING", "NOTICE"))]
    if not files:
        raise RuntimeError(f"Missing license for {name}")
    for i, file in enumerate(files):
        shutil.copyfile(dist.locate_file(file), dest / f"{name}-{i}-{file.name}")
    sources.append(f"{name} {version} https://pypi.org/project/{name}/{version}/")
(dest / "Sources.txt").write_text("\n".join(sources) + "\n")
