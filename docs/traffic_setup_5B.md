# Traffic Setup 5B

Date: 2026-04-17
Operator: Codex
Status: active runbook for the currently deployed 5B-style live workload

## Scope

- Remote EC2: `ubuntu@13.228.30.238`
- SSH key: `chainscope-deploy.pem`
- Target database: `chainscope_formal`
- Target host: `gateway01.ap-southeast-1.prod.aws.tidbcloud.com:4000`
- Remote workload root: `/home/ubuntu/chainscope_workload`
- Active service: `chainscope-live.service`
- Active log path: `/home/ubuntu/chainscope_workload/logs/live-$(date +%F).log`
- Secrets policy: usernames and endpoints are kept for reproducibility; passwords are masked in this document and must be filled from the secure source when redeploying

## What This Version Is

This document records the currently deployed live workload shape that was introduced after the smoothing update on 2026-04-17.

Compared with the older `docs/traffic_setup.md` runbook, this version changes the runtime behavior in three important ways:

1. `price_history` is refreshed in rolling shards instead of a single periodic burst.
2. `pool_stats_live` is refreshed in rolling shards instead of a whole-table upsert burst.
3. `swap_transactions` prune pressure is intentionally suppressed so the service does not create long-running `DELETE FROM swap_transactions ... LIMIT ...` waves.

This is the currently deployed runtime on the EC2. It is tuned primarily to smooth write-side metrics and keep the service continuously running, not to maximize read QPS.

## Current Effective Parameters

The following values are the current effective contents of `/home/ubuntu/chainscope_workload/chainscope-live.env` on the EC2, with the password masked:

```dotenv
MYSQL_HOST=gateway01.ap-southeast-1.prod.aws.tidbcloud.com
MYSQL_PORT=4000
MYSQL_USER=2oigyvpwJeAiKAo.root
MYSQL_PASSWORD=***
MYSQL_DB=chainscope_formal
MYSQL_SSL=off
MYSQL_IGNORE_ERRORS=2013,2006,1205,1213,1105,9004

PROFILE=validation
TOKEN_COUNT=5000
POOL_COUNT=5000
WALLET_COUNT=100000
HISTORY_HOURS=720
CANDLE_INTERVAL_MIN=5

THREADS=32
REPORT_INTERVAL=5
CHUNK_SECONDS=3600
EVENTS=1000000000
RATE=250
WRITE_RATIO=70

LIVE_BATCH_SIZE=1
LIVE_SWAP_INSERTS_PER_SEC=500
LIVE_SWAP_RETENTION=10000000000
LIVE_SWAP_RETENTION_SLACK=100000000
LIVE_SWAP_RETENTION_DELETE_BATCH_SIZE=50000
LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC=86400

LIVE_CANDLE_ACTIVE_POOL_COUNT=500
LIVE_CANDLE_REFRESH_INTERVAL_SEC=2
LIVE_CANDLE_SHARD_INTERVAL_SEC=1

LIVE_POOL_STATS_REFRESH_INTERVAL_SEC=30
LIVE_POOL_STATS_SHARD_INTERVAL_SEC=3

LIVE_EVENT_REFRESH_INTERVAL_SEC=5
LIVE_EVENT_BATCH_MIN=42
LIVE_EVENT_BATCH_MAX=58

HOT_POOL_RATIO=0.15
TOP_POOL_VOLUME_SHARE=0.65

READ_POOL_DETAIL_WEIGHT=25
READ_TRENDING_WEIGHT=35
READ_CANDLES_WEIGHT=20
READ_SEARCH_WEIGHT=10
READ_AGGREGATION_WEIGHT=10
```

## Current Workload Logic

The currently deployed behavior comes from:

- `sysbench_dex_loadgen/run_live.lua`
- `sysbench_dex_loadgen/lib/live_workload.lua`
- `sysbench_dex_loadgen/lib/history.lua`
- `sysbench_dex_loadgen/lib/derive.lua`
- `sysbench_dex_loadgen/lib/read_queries.lua`

### Runtime Scheduling Model

- Every sysbench event chooses `write` or `read` by calling `live_workload.select_statement_path(...)`.
- The intended statement mix is `70%` write / `30%` read, based on coordinator-side running counters.
- All threads can emit `swap_transactions`.
- Only the coordinator thread emits:
  - `price_history`
  - `pool_stats_live`
  - `defi_events`
  - retention pruning when it is enabled

This means the swap stream is parallelized, while the derived-table maintenance is serialized and cadence-controlled.

### Swap Stream

Current target:

- `LIVE_SWAP_INSERTS_PER_SEC=500`
- `LIVE_BATCH_SIZE=1`

Behavior:

- `append_recent_swaps(...)` emits continuous insert traffic into `swap_transactions`.
- The pool distribution is not flat-uniform.
- Pools are loaded from `pools ORDER BY volume_24h DESC, liquidity_usd DESC, address ASC LIMIT POOL_COUNT`.
- The picker applies hot-pool skew on top of the loaded ordering:
  - `HOT_POOL_RATIO=0.15`
  - `TOP_POOL_VOLUME_SHARE=0.65`
- This keeps more write traffic on historically active pools and tokens rather than spreading writes evenly across all pools.

### Price History

Current target:

- top `500` active pools
- refresh window `2s`
- shard interval `1s`

Behavior:

- The implementation still writes to the `price_history` table using the existing `5 min` candle bucket model because `CANDLE_INTERVAL_MIN=5`.
- Instead of one large periodic refresh, the coordinator refreshes only one shard of the active-pool set per tick.
- With:
  - `LIVE_CANDLE_ACTIVE_POOL_COUNT=500`
  - `LIVE_CANDLE_REFRESH_INTERVAL_SEC=2`
  - `LIVE_CANDLE_SHARD_INTERVAL_SEC=1`
- the active pool set is split into `2` shards, so about `250` pools are refreshed per second and the full active set is covered every `2s`.
- Each shard refresh replaces the current `5 min` candle row for its pools, so the data shape is smoother even though the storage model remains a `5 min` OHLCV table.

### Pool Stats Live

Current target:

- refresh the full logical pool set every `30s`
- spread the writes across the interval

Behavior:

- `pool_stats_live` is updated with shard-specific `REPLACE INTO ... SELECT ...` SQL.
- With:
  - `LIVE_POOL_STATS_REFRESH_INTERVAL_SEC=30`
  - `LIVE_POOL_STATS_SHARD_INTERVAL_SEC=3`
- the full cycle is split into `10` shards.
- Each tick refreshes only one shard using a predicate of the form:
  - `MOD(CRC32(p.address), shard_count) = shard_index`
- This avoids the earlier whole-table upsert burst and makes the table refresh look like a rolling stream.

### DeFi Events

Current target:

- `42-58` new rows every `5s`
- expected envelope: about `504-696 events/min`

Behavior:

- `append_live_events(...)` samples recent swaps and pools and inserts a small batch every `5s`.
- Classification is now:
  - `smart_money` when `wallet_profiles.label = 'smart_money'`, `side = 'buy'`, and `usd_value >= 5000`
  - `whale` when `usd_value >= 10000`
  - `large_trade` for the remaining larger swaps
- Descriptions use compact natural-language phrases such as:
  - `whale bought 45.5K JTO $159K via Meteora`
  - `smart money bought 3.4K JTO $12K via Meteora`

### Prune / Retention

The earlier wave pattern was dominated by retention deletes such as:

```sql
DELETE FROM swap_transactions
ORDER BY timestamp ASC, generation_key ASC
LIMIT 50000
```

The currently deployed runtime suppresses that pressure by keeping retention far above the current table estimate:

- `LIVE_SWAP_RETENTION=10000000000`
- `LIVE_SWAP_RETENTION_SLACK=100000000`
- `LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC=86400`

This is not a true code-level disable switch, but operationally it prevents prune from firing during the current run.

### Read-Side Workload

The read mix is driven by `sysbench_dex_loadgen/lib/read_queries.lua`.

Current weights:

- `READ_POOL_DETAIL_WEIGHT=25`
- `READ_TRENDING_WEIGHT=35`
- `READ_CANDLES_WEIGHT=20`
- `READ_SEARCH_WEIGHT=10`
- `READ_AGGREGATION_WEIGHT=10`

Current read query types:

- pool detail point lookup
- screener-style filtered list
- candlestick history from `price_history`
- token search autocomplete
- SQL-console-style recent aggregation over `swap_transactions`

## Deployment Logic

The currently deployed runtime uses this deployment model:

1. Sync the workload code to the EC2.
2. Write `/home/ubuntu/chainscope_workload/chainscope-live.env`.
3. Write `/home/ubuntu/chainscope_workload/run_live_supervisor.sh`.
4. Ensure the `chainscope-live.service` systemd unit exists.
5. Restart the service.
6. Verify service state, logs, statement mix, and processlist.

The deployment intentionally keeps the workload in a restart loop so it stays resident unless the operator explicitly stops the service.

## Step-by-Step Deployment

### 1. Confirm access to the EC2

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'hostname; pwd; uname -a'
```

### 2. Sync the workload code

For a full refresh, sync the whole `sysbench_dex_loadgen/` tree:

```bash
rsync -az --delete \
  -e 'ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no' \
  --exclude '.git' \
  --exclude 'record' \
  --exclude '.last_monitor_dir' \
  --exclude '.last_recover_dir' \
  --exclude 'findings.md' \
  --exclude 'progress.md' \
  --exclude 'task_plan.md' \
  /Users/yocha/workspace/pingcap/pov_projs/chainscope_workload/sysbench_dex_loadgen/ \
  ubuntu@13.228.30.238:/home/ubuntu/chainscope_workload/sysbench_dex_loadgen/
```

For the 2026-04-17 smoothing patch, the minimal hot update was:

```bash
scp -i chainscope-deploy.pem -o StrictHostKeyChecking=no \
  sysbench_dex_loadgen/lib/config.lua \
  sysbench_dex_loadgen/lib/history.lua \
  sysbench_dex_loadgen/lib/live_workload.lua \
  sysbench_dex_loadgen/lib/derive.lua \
  ubuntu@13.228.30.238:/home/ubuntu/chainscope_workload/sysbench_dex_loadgen/lib/
```

### 3. Write the current env file

```bash
cat <<'EOF' | ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'cat > /home/ubuntu/chainscope_workload/chainscope-live.env && chmod 600 /home/ubuntu/chainscope_workload/chainscope-live.env'
MYSQL_HOST=gateway01.ap-southeast-1.prod.aws.tidbcloud.com
MYSQL_PORT=4000
MYSQL_USER=2oigyvpwJeAiKAo.root
MYSQL_PASSWORD=***
MYSQL_DB=chainscope_formal
MYSQL_SSL=off
MYSQL_IGNORE_ERRORS=2013,2006,1205,1213,1105,9004
PROFILE=validation
TOKEN_COUNT=5000
POOL_COUNT=5000
WALLET_COUNT=100000
HISTORY_HOURS=720
CANDLE_INTERVAL_MIN=5
THREADS=32
REPORT_INTERVAL=5
CHUNK_SECONDS=3600
EVENTS=1000000000
RATE=250
WRITE_RATIO=70
LIVE_BATCH_SIZE=1
LIVE_SWAP_INSERTS_PER_SEC=500
LIVE_SWAP_RETENTION=10000000000
LIVE_SWAP_RETENTION_SLACK=100000000
LIVE_SWAP_RETENTION_DELETE_BATCH_SIZE=50000
LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC=86400
LIVE_CANDLE_ACTIVE_POOL_COUNT=500
LIVE_CANDLE_REFRESH_INTERVAL_SEC=2
LIVE_CANDLE_SHARD_INTERVAL_SEC=1
LIVE_POOL_STATS_REFRESH_INTERVAL_SEC=30
LIVE_POOL_STATS_SHARD_INTERVAL_SEC=3
LIVE_EVENT_REFRESH_INTERVAL_SEC=5
LIVE_EVENT_BATCH_MIN=42
LIVE_EVENT_BATCH_MAX=58
HOT_POOL_RATIO=0.15
TOP_POOL_VOLUME_SHARE=0.65
READ_POOL_DETAIL_WEIGHT=25
READ_TRENDING_WEIGHT=35
READ_CANDLES_WEIGHT=20
READ_SEARCH_WEIGHT=10
READ_AGGREGATION_WEIGHT=10
EOF
```

Notes:

- Keep `MYSQL_SSL=off` for this deployed sysbench path because that is the currently validated setting on this EC2.
- Do not lower retention back to the current row estimate unless you explicitly want prune deletes again.

### 4. Write the supervisor script

```bash
cat <<'EOF' | ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'cat > /home/ubuntu/chainscope_workload/run_live_supervisor.sh && chmod 755 /home/ubuntu/chainscope_workload/run_live_supervisor.sh'
#!/usr/bin/env bash
set -uo pipefail

ROOT_DIR="/home/ubuntu/chainscope_workload/sysbench_dex_loadgen"
ENV_FILE="/home/ubuntu/chainscope_workload/chainscope-live.env"
LOG_DIR="/home/ubuntu/chainscope_workload/logs"

mkdir -p "$LOG_DIR"
source "$ENV_FILE"

while true; do
  log_file="$LOG_DIR/live-$(date +%F).log"
  start_ts="$(date -Is)"
  {
    echo "==== ${start_ts} starting live chunk ===="
    "$ROOT_DIR/run.sh" live \
      --mysql-host="$MYSQL_HOST" \
      --mysql-port="$MYSQL_PORT" \
      --mysql-user="$MYSQL_USER" \
      --mysql-password="$MYSQL_PASSWORD" \
      --mysql-db="$MYSQL_DB" \
      --mysql-ssl="$MYSQL_SSL" \
      --mysql-ignore-errors="$MYSQL_IGNORE_ERRORS" \
      --profile="$PROFILE" \
      --token-count="$TOKEN_COUNT" \
      --pool-count="$POOL_COUNT" \
      --wallet-count="$WALLET_COUNT" \
      --history-hours="$HISTORY_HOURS" \
      --candle-interval-min="$CANDLE_INTERVAL_MIN" \
      --threads="$THREADS" \
      --report-interval="$REPORT_INTERVAL" \
      --time="$CHUNK_SECONDS" \
      --events="$EVENTS" \
      --rate="$RATE" \
      --write-ratio="$WRITE_RATIO" \
      --live-batch-size="$LIVE_BATCH_SIZE" \
      --live-swap-inserts-per-sec="$LIVE_SWAP_INSERTS_PER_SEC" \
      --live-swap-retention="$LIVE_SWAP_RETENTION" \
      --live-swap-retention-slack="$LIVE_SWAP_RETENTION_SLACK" \
      --live-swap-retention-delete-batch-size="$LIVE_SWAP_RETENTION_DELETE_BATCH_SIZE" \
      --live-swap-retention-check-interval-sec="$LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC" \
      --live-candle-active-pool-count="$LIVE_CANDLE_ACTIVE_POOL_COUNT" \
      --live-candle-refresh-interval-sec="$LIVE_CANDLE_REFRESH_INTERVAL_SEC" \
      --live-candle-shard-interval-sec="$LIVE_CANDLE_SHARD_INTERVAL_SEC" \
      --live-pool-stats-refresh-interval-sec="$LIVE_POOL_STATS_REFRESH_INTERVAL_SEC" \
      --live-pool-stats-shard-interval-sec="$LIVE_POOL_STATS_SHARD_INTERVAL_SEC" \
      --live-event-refresh-interval-sec="$LIVE_EVENT_REFRESH_INTERVAL_SEC" \
      --live-event-batch-min="$LIVE_EVENT_BATCH_MIN" \
      --live-event-batch-max="$LIVE_EVENT_BATCH_MAX" \
      --hot-pool-ratio="$HOT_POOL_RATIO" \
      --top-pool-volume-share="$TOP_POOL_VOLUME_SHARE" \
      --read-pool-detail-weight="$READ_POOL_DETAIL_WEIGHT" \
      --read-trending-weight="$READ_TRENDING_WEIGHT" \
      --read-candles-weight="$READ_CANDLES_WEIGHT" \
      --read-search-weight="$READ_SEARCH_WEIGHT" \
      --read-aggregation-weight="$READ_AGGREGATION_WEIGHT"
    rc=$?
    echo "==== $(date -Is) live chunk exited rc=${rc} ===="
  } >>"$log_file" 2>&1
  sleep 5
done
EOF
```

Important:

- The smoothing logic depends on the supervisor passing:
  - `--live-candle-shard-interval-sec`
  - `--live-pool-stats-shard-interval-sec`
  - `--top-pool-volume-share`
- If those flags are missing, the runtime falls back toward the older burstier shape.

### 5. Ensure the systemd unit exists

```bash
cat <<'EOF' | ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo tee /etc/systemd/system/chainscope-live.service >/dev/null'
[Unit]
Description=Chainscope live HTAP workload
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=ubuntu
WorkingDirectory=/home/ubuntu/chainscope_workload/sysbench_dex_loadgen
ExecStart=/bin/bash /home/ubuntu/chainscope_workload/run_live_supervisor.sh
Restart=always
RestartSec=5
KillSignal=SIGINT
SuccessExitStatus=0 143

[Install]
WantedBy=multi-user.target
EOF
```

### 6. Validate before starting

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'bash -n /home/ubuntu/chainscope_workload/run_live_supervisor.sh && \
   sudo systemd-analyze verify /etc/systemd/system/chainscope-live.service'
```

### 7. Start or restart the workload

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl daemon-reload && \
   sudo systemctl enable chainscope-live.service && \
   sudo systemctl restart chainscope-live.service && \
   sleep 5 && \
   sudo systemctl --no-pager --full status chainscope-live.service'
```

### 8. Verify the deployment

Service and process checks:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'systemctl is-active chainscope-live.service && \
   pgrep -af "run_live_supervisor|sysbench .*/run_live.lua" || true'
```

Log checks:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'tail -n 80 /home/ubuntu/chainscope_workload/logs/live-$(date +%F).log'
```

Statement mix checks:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'grep -n "LIVE_STATEMENT_MIX" /home/ubuntu/chainscope_workload/logs/live-$(date +%F).log | tail -n 10'
```

Prune safety check:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments -u "2oigyvpwJeAiKAo.root" \
    -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com \
    -P 4000 -p"***" -D chainscope_formal \
    -Nse "SHOW FULL PROCESSLIST;" | grep -F "DELETE FROM swap_transactions" || true'
```

Short DB-side freshness checks:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments -u "2oigyvpwJeAiKAo.root" \
    -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com \
    -P 4000 -p"***" -D chainscope_formal -Nse "
      SELECT COUNT(*) FROM defi_events
      WHERE created_at >= UTC_TIMESTAMP() - INTERVAL 2 MINUTE;
      SELECT COUNT(*) FROM pool_stats_live
      WHERE updated_at >= UTC_TIMESTAMP() - INTERVAL 2 MINUTE;
      SELECT COUNT(*) FROM price_history
      WHERE timestamp >= UNIX_TIMESTAMP(UTC_TIMESTAMP() - INTERVAL 5 MINUTE) * 1000;
    "'
```

## Operational Notes

### To stop the workload

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl stop chainscope-live.service && \
   sleep 3 && \
   systemctl is-active chainscope-live.service || true'
```

### To inspect the current remote env and supervisor

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sed -n "1,220p" /home/ubuntu/chainscope_workload/chainscope-live.env && \
   printf "\n====SUPERVISOR====\n" && \
   sed -n "1,260p" /home/ubuntu/chainscope_workload/run_live_supervisor.sh'
```

### To patch only the smoothing logic

If only the scheduling/event logic changed and the rest of the tree is unchanged, sync these files and restart:

- `sysbench_dex_loadgen/lib/config.lua`
- `sysbench_dex_loadgen/lib/history.lua`
- `sysbench_dex_loadgen/lib/live_workload.lua`
- `sysbench_dex_loadgen/lib/derive.lua`

### Current Known Gap

This deployment is intentionally smoother than the older bursty version, but it is not yet the final throughput calibration.

As of the latest recorded run:

- prune delete waves were removed
- write-side cadence became more continuous
- read-side throughput was still below the aspirational `1000-2000 QPS` target
- the observed live event insertion rate in the latest verification window was still below the aspirational `500-700/min` target

Use this document as the runbook for the currently deployed version, not as a claim that the performance target is fully closed.
