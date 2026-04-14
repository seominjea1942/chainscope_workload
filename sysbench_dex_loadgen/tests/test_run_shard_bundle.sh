#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

output="$tmpdir/output.txt"

bash sysbench_dex_loadgen/tools/run_shard_bundle.sh \
  --dry-run \
  --workdir=/home/ubuntu/chainscope_workload \
  --log-dir=/home/ubuntu/chainscope_logs \
  --shards=3,7,11 \
  -- \
  ./sysbench_dex_loadgen/run.sh seed \
  --phase=shard-prepare \
  --run-id=test-run \
  --shard-count=32 \
  --resume-from=swaps \
  --insert-batch-size=30000 >"$output"

grep -q "run-shard-3.sh" "$output"
grep -q "run-shard-7.sh" "$output"
grep -q "run-shard-11.sh" "$output"
grep -q -- "--shard-id=3" "$output"
grep -q -- "--shard-id=7" "$output"
grep -q -- "--shard-id=11" "$output"
grep -q "nohup bash /home/ubuntu/chainscope_workload/run-shard-3.sh" "$output"
grep -q "nohup bash /home/ubuntu/chainscope_workload/run-shard-11.sh" "$output"

if grep -q -- "--shard-id=3 .* --shard-id=7" "$output"; then
  echo "dry-run output merged shard commands unexpectedly" >&2
  exit 1
fi

echo "ok"
