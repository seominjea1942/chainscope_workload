#!/usr/bin/env bash
set -euo pipefail

grep -q 'phase=bootstrap' README.md
grep -q 'phase=shard-prepare' sysbench_dex_loadgen/CONFIGURATION.md
grep -q 'phase=materialize' docs/command-reference.md
grep -q 'validation profile' sysbench_dex_loadgen/README.md
