#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TEST_DB:-chainscope_shard_fact_ownership}"
MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"
"${MYSQL[@]}" "$DB" < sysbench_dex_loadgen/tests/drop_all.sql

sysbench sysbench_dex_loadgen/prepare_full.lua \
  --mysql-host="$HOST" \
  --mysql-port="$PORT" \
  --mysql-user="$USER" \
  --mysql-password="$PASS" \
  --mysql-db="$DB" \
  --profile=validation \
  --schema-mode=portable \
  --phase=bootstrap \
  --token-count=128 \
  --pool-count=256 \
  --hot-pool-count=32 \
  --warm-pool-count=96 \
  --swap-count=1000 \
  --history-hours=24 \
  --candle-interval-min=60 \
  run >/dev/null

for shard_id in 0 1; do
  sysbench sysbench_dex_loadgen/prepare_full.lua \
    --mysql-host="$HOST" \
    --mysql-port="$PORT" \
    --mysql-user="$USER" \
    --mysql-password="$PASS" \
    --mysql-db="$DB" \
    --profile=validation \
    --schema-mode=portable \
    --phase=shard-prepare \
    --run-id=ownership-run \
    --shard-count=2 \
    --shard-id="$shard_id" \
    --token-count=128 \
    --pool-count=256 \
    --hot-pool-count=32 \
    --warm-pool-count=96 \
    --swap-count=1000 \
    --history-hours=24 \
    --candle-interval-min=60 \
    run >/dev/null
done

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM price_history WHERE generation_key LIKE 'ph:ownership-run:0:%';
SELECT COUNT(*) FROM price_history WHERE generation_key LIKE 'ph:ownership-run:1:%';
SELECT COUNT(*) FROM swap_transactions WHERE generation_key LIKE 'sw:ownership-run:0:%';
SELECT COUNT(*) FROM swap_transactions WHERE generation_key LIKE 'sw:ownership-run:1:%';
SELECT COUNT(*)
FROM price_history
WHERE generation_key LIKE 'ph:ownership-run:0:%'
  AND MOD(CRC32(pool_address), 2) <> 0;
SELECT COUNT(*)
FROM price_history
WHERE generation_key LIKE 'ph:ownership-run:1:%'
  AND MOD(CRC32(pool_address), 2) <> 1;
SELECT COUNT(*)
FROM swap_transactions
WHERE generation_key LIKE 'sw:ownership-run:0:%'
  AND MOD(CRC32(pool_address), 2) <> 0;
SELECT COUNT(*)
FROM swap_transactions
WHERE generation_key LIKE 'sw:ownership-run:1:%'
  AND MOD(CRC32(pool_address), 2) <> 1;
SQL
))

test "${results[0]}" -gt 0
test "${results[1]}" -gt 0
test "${results[2]}" -gt 0
test "${results[3]}" -gt 0
test "${results[4]}" = "0"
test "${results[5]}" = "0"
test "${results[6]}" = "0"
test "${results[7]}" = "0"
