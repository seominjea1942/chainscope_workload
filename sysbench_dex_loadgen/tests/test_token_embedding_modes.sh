#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

help_output="$(sysbench "$ROOT_DIR/prepare_full.lua" help)"
grep -q "token-embedding-mode" <<<"$help_output"
grep -q "embedding-model" <<<"$help_output"

python3 "$ROOT_DIR/tools/generate_token_embeddings.py" \
  --mode=synthetic \
  --dim=8 \
  --input-json='[{"address":"token_a","name":"Alpha","symbol":"ALP"}]' \
  | grep -q '"embedding"'
