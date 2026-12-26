#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
PY="$PWD/build/mlx-env/bin/python"
if [[ ! -x "$PY" ]]; then python3 -m venv build/mlx-env; fi
"$PY" -m pip install --disable-pip-version-check -r Tools/requirements.txt
"$PY" -m PyInstaller --noconfirm --clean --onedir --name LisvoQwen \
    --distpath build/helper --workpath build/freeze --specpath build \
    --collect-all mlx --collect-data mlx_qwen3_asr --exclude-module hf_xet \
    Tools/qwen.py
