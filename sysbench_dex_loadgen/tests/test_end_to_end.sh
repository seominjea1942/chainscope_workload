#!/usr/bin/env bash
set -euo pipefail

test -f sysbench_dex_loadgen/README.md
test -f sysbench_dex_loadgen/CONFIGURATION.md
test -f sysbench_dex_loadgen/run.sh
grep -q "Quick Start" sysbench_dex_loadgen/README.md
grep -q "schema-mode" sysbench_dex_loadgen/README.md
grep -q "pool_stats_live" sysbench_dex_loadgen/README.md
grep -q "pattern_embeddings" sysbench_dex_loadgen/README.md
grep -q "pattern_shape_embeddings" sysbench_dex_loadgen/README.md
grep -q "pool_snapshots" sysbench_dex_loadgen/README.md
grep -q "performance_metrics" sysbench_dex_loadgen/README.md
grep -q "event_templates" sysbench_dex_loadgen/README.md
grep -q "api_cache" sysbench_dex_loadgen/README.md
grep -q -- "--profile" sysbench_dex_loadgen/CONFIGURATION.md
grep -q -- "--schema-mode" sysbench_dex_loadgen/CONFIGURATION.md
grep -q -- "--schema-only" sysbench_dex_loadgen/CONFIGURATION.md
