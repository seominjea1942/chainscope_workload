#!/usr/bin/env bash
set -euo pipefail

output="$(sysbench sysbench_dex_loadgen/prepare_full.lua help 2>&1 || true)"
grep -q -- "--profile" <<<"$output"
grep -q -- "--swap-count" <<<"$output"
grep -q -- "--catalog-path" <<<"$output"
grep -q -- "--dry-run" <<<"$output"
