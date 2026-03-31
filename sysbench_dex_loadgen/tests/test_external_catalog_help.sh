#!/usr/bin/env bash
set -euo pipefail

output="$(sysbench sysbench_dex_loadgen/prepare_full.lua help 2>&1 || true)"
grep -q -- "--catalog-path" <<<"$output"
