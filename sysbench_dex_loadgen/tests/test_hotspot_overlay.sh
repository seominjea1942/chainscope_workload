#!/usr/bin/env bash
set -euo pipefail

HOST="${TIDB_HOST:-127.0.0.1}"
PORT="${TIDB_PORT:-4000}"
USER="${TIDB_USER:-root}"
PASS="${TIDB_PASS:-}"
DB="${TEST_DB:-chainscope_hotspot_overlay}"
MYSQL=(mysql -N -h "$HOST" -P "$PORT" -u "$USER")

if [ -n "$PASS" ]; then
  MYSQL+=(-p"$PASS")
fi

mysql -h "$HOST" -P "$PORT" -u "$USER" ${PASS:+-p"$PASS"} -e "CREATE DATABASE IF NOT EXISTS \`$DB\`;"
"${MYSQL[@]}" "$DB" < sysbench_dex_loadgen/tests/drop_all.sql

common_args=(
  --mysql-host="$HOST"
  --mysql-port="$PORT"
  --mysql-user="$USER"
  --mysql-password="$PASS"
  --mysql-db="$DB"
  --profile=validation
  --schema-mode=portable
  --token-count=96
  --pool-count=192
  --hot-pool-count=12
  --warm-pool-count=48
  --swap-count=1200
  --event-count=256
  --history-hours=24
  --candle-interval-min=60
)

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${common_args[@]}" \
  --phase=bootstrap \
  run >/dev/null

for shard_id in 0 1; do
  sysbench sysbench_dex_loadgen/prepare_full.lua \
    "${common_args[@]}" \
    --phase=shard-prepare \
    --run-id=hotspot-run \
    --shard-count=2 \
    --shard-id="$shard_id" \
    run >/dev/null
done

sysbench sysbench_dex_loadgen/prepare_full.lua \
  "${common_args[@]}" \
  --phase=materialize \
  --run-id=hotspot-run \
  run >/dev/null

results=($("${MYSQL[@]}" "$DB" <<'SQL'
SELECT COUNT(*) FROM defi_events WHERE description LIKE 'Hot pool momentum on %';
SELECT COUNT(DISTINCT pool_address)
FROM defi_events
WHERE description LIKE 'Hot pool momentum on %';
SELECT COUNT(DISTINCT e.pool_address)
FROM defi_events e
JOIN (
  SELECT address
  FROM pools
  ORDER BY volume_24h DESC, address
  LIMIT 12
) hot ON hot.address = e.pool_address
WHERE e.description LIKE 'Hot pool momentum on %';
SELECT COUNT(DISTINCT e.pool_address)
FROM defi_events e
JOIN (
  SELECT address
  FROM pools
  ORDER BY volume_24h ASC, address
  LIMIT 12
) cold ON cold.address = e.pool_address
WHERE e.description LIKE 'Hot pool momentum on %';
SQL
))

test "${results[0]}" -gt 0
test "${results[1]}" -ge 6
test "${results[1]}" = "${results[2]}"
test "${results[3]}" = "0"
