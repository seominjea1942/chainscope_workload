#!/usr/bin/env bash
set -euo pipefail

test -f sysbench_dex_loadgen/README.md
test -f sysbench_dex_loadgen/CONFIGURATION.md
test -f sysbench_dex_loadgen/run.sh
grep -q "Quick Start" sysbench_dex_loadgen/README.md
grep -q -- "--profile" sysbench_dex_loadgen/CONFIGURATION.md
