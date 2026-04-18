#!/usr/bin/env bash
set -euo pipefail

db="${TEST_DB:-chainscope_demo}"

mysql --host=127.0.0.1 --port=4000 --user=root -Nse \
  "CREATE DATABASE IF NOT EXISTS \`${db}\`"

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host=127.0.0.1 \
  --mysql-port=4000 \
  --mysql-user=root \
  --mysql-db="$db" \
  --profile=validation \
  --schema-mode=portable \
  --schema-only run

mysql --host=127.0.0.1 --port=4000 --user=root "$db" -Nse \
  "SHOW TABLES LIKE 'prepare_runs'" | grep -q '^prepare_runs$'

mysql --host=127.0.0.1 --port=4000 --user=root "$db" -Nse \
  "SHOW TABLES LIKE 'prepare_shard_progress'" | grep -q '^prepare_shard_progress$'

mysql --host=127.0.0.1 --port=4000 --user=root "$db" -Nse \
  "SHOW TABLES LIKE 'prepare_append_shard_leases'" | grep -q '^prepare_append_shard_leases$'

mysql --host=127.0.0.1 --port=4000 --user=root "$db" -Nse \
  "SHOW TABLES LIKE 'prepare_append_swap_batches'" | grep -q '^prepare_append_swap_batches$'
