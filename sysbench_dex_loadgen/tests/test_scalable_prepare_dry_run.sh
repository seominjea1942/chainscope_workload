#!/usr/bin/env bash
set -euo pipefail

output="$(sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db=chainscope_demo \
  --profile=validation \
  --token-count=5000 \
  --pool-count=8000 \
  --shard-count=2 \
  --phase=shard-prepare \
  --run-id=dry-run-demo \
  --resume-from=swaps \
  --hot-pool-count=200 \
  --warm-pool-count=1200 \
  --dry-run run 2>&1 || true)"

printf '%s\n' "$output" | grep -q 'token_count: 5000'
printf '%s\n' "$output" | grep -q 'pool_count: 8000'
printf '%s\n' "$output" | grep -q 'phase: shard-prepare'
printf '%s\n' "$output" | grep -q 'shard_count: 2'
printf '%s\n' "$output" | grep -q 'hot_pool_count: 200'
printf '%s\n' "$output" | grep -q 'resume_from: swaps'
