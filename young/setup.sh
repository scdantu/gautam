#!/bin/bash
# One-time setup on a Young login node (young-ng). Usage: bash <gautam folder>/young/setup.sh
set -euo pipefail
G="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$G"
echo "Gautam folder: $G"
echo "== 1. Python environment (uv) =="
if ! command -v uv >/dev/null; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi
[ -d .venv-young ] || uv venv .venv-young --python 3.12
source .venv-young/bin/activate
echo "== 2. PyTorch (standard build includes CUDA on x86 Linux) and Gautam =="
uv pip install torch
uv pip install -e "$G"
echo "== 3. Embedding model into $G/.hf =="
export HF_HOME="$G/.hf"
python -c "from sentence_transformers import SentenceTransformer as S; S('Qwen/Qwen3-Embedding-0.6B', device='cpu'); print('model cached')"
echo "== 4. Library to use =="
DB=$(python -c "import os; os.environ['GAUTAM_CONFIG']='$G/young/gautam.young.toml'; from gautam.config import load_config; print(load_config().db_path)")
ls -lh "$DB" 2>/dev/null || echo "!! No library at $DB: copy data_isambard/gautam.sqlite there, or edit [data] dir in young/gautam.young.toml"
python -c "import torch; print('torch', torch.__version__, '| CUDA build', torch.version.cuda)"
echo
echo "Next, from $G:"
echo "  GAUTAM_STEP=check sbatch young/job.sbatch      # 1 minute: what the GPU node can reach"
