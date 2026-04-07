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

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE_DIR="$ROOT_DIR/tests/fixtures/external_catalog"

catalog_output="$(sysbench sysbench_dex_loadgen/prepare_full.lua \
  --profile=large \
  --catalog-path="$FIXTURE_DIR" \
  --dry-run=true \
  run)"

grep -q "token_count: 4" <<<"$catalog_output"
grep -q "pool_count: 3" <<<"$catalog_output"
