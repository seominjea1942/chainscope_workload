#!/usr/bin/env bash
set -euo pipefail

output="$(sysbench sysbench_dex_loadgen/prepare_full.lua \
  --profile=tiny \
  --swap-count=20000 \
  --dry-run=true \
  run)"

grep -q "profile: tiny" <<<"$output"
grep -q "pool_count: 48" <<<"$output"
grep -q "swap_count: 20000" <<<"$output"
grep -q "history_hours: 720" <<<"$output"
