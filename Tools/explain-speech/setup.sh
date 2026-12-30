#!/bin/zsh
# Installs Explain's speech model (Whisper large-v3-turbo, MIT, free, about 1.6 GB plus its Python packages) where
# Vorssaint looks for it. Needs uv. Without it Explain falls back to Apple's speech models. Safe to run again.
set -euo pipefail
here="${0:A:h}"
home="$HOME/Library/Application Support/com.vorssaint.utils/Explain Speech"
mkdir -p "$home"
[[ -x "$home/venv/bin/python" ]] || uv venv --python 3.12 "$home/venv"
uv pip install --python "$home/venv/bin/python" "mlx-whisper==0.4.3"
if [[ ! -e "$home/model/config.json" ]]; then
    # Through the shared cache, then a copy of its own so a cache clean-up doesn't take it.
    source=$("$home/venv/bin/python" -c 'from huggingface_hub import snapshot_download as s; print(s("mlx-community/whisper-large-v3-turbo"))')
    rm -rf "$home/model.partial"
    cp -cRL "$source" "$home/model.partial"
    mv "$home/model.partial" "$home/model"
fi
cp "$here/transcribe.py" "$home/transcribe.py"
echo "Explain's speech model is ready in $home"
