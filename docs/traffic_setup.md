# Traffic Setup Log

Date: 2026-04-13
Operator: Codex
Status: in progress

## Scope

- Remote EC2: `ubuntu@13.228.30.238`
- SSH key: `chainscope-deploy.pem`
- Target database: `chainscope_formal`
- Target host: `gateway01.ap-southeast-1.prod.aws.tidbcloud.com:4000`
- Secrets policy: command structure is recorded, but passwords and other sensitive literals are masked in this document

## Step Log

### 1. Confirm remote host access

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 'hostname; pwd; uname -a'
```

Result:

- Connected successfully
- Hostname: `ip-10-0-29-153`
- Working directory: `/home/ubuntu`
- OS: Ubuntu 24.04 on x86_64

### 2. Check existing toolchain on the EC2

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'command -v mysql || true; command -v sysbench || true; command -v git || true; command -v lua || true; command -v rsync || true'
```

Result:

- `mysql`: present at `/usr/bin/mysql`
- `git`: present at `/usr/bin/git`
- `rsync`: present at `/usr/bin/rsync`
- `sysbench`: not present
- `lua`: not present in `PATH`

### 3. Check remote machine capacity

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'nproc; free -h; df -h /'
```

Result:

- vCPU: `4`
- Memory: about `15 GiB`
- Root disk: about `193 GiB`, `178 GiB` available

### 4. Refresh apt metadata on the EC2

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo apt-get update >/tmp/apt-update.log 2>&1 && tail -n 20 /tmp/apt-update.log'
```

Result:

- `apt-get update` completed successfully
- Ubuntu and Docker package metadata refreshed

### 5. Attempt initial database connectivity check from the EC2

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com -P 4000 \
    -u "2oigyvpwJeAiKAo.root" -p"***" -D chainscope_formal \
    -e "SELECT NOW(), COUNT(*) AS pools, (SELECT COUNT(*) FROM swap_transactions) AS swaps FROM pools;"'
```

Result:

- Connection command started successfully from the EC2
- The first probe used a heavyweight count query and did not return a quick result
- A lighter readiness query will be used in the next step

### 6. Install `sysbench` on the EC2

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo apt-get install -y sysbench >/tmp/apt-install-sysbench.log 2>&1 && tail -n 40 /tmp/apt-install-sysbench.log'
```

Result:

- Installed `sysbench 1.0.20`
- `libmysqlclient` and LuaJIT runtime were installed as dependencies

### 7. Re-check TiDB Cloud connectivity with a lightweight query

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com -P 4000 \
    -u "2oigyvpwJeAiKAo.root" -p"***" -D chainscope_formal \
    -e "SELECT NOW() AS now_ts, DATABASE() AS db_name; \
        SELECT address, dex, volume_24h FROM pools ORDER BY volume_24h DESC LIMIT 3;"'
```

Result:

- TiDB Cloud connectivity confirmed from the EC2
- Returned current database name and top 3 high-volume pools

### 8. Inspect `sysbench` MySQL runtime flags

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sysbench --help | egrep "mysql-(ignore-errors|ssl|host|port|user|password|db)"'
```

Result:

- Confirmed support for:
  - `--mysql-ssl`
  - `--mysql-ignore-errors`
  - standard MySQL connection flags

### 9. Create the remote workload directory

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mkdir -p ~/chainscope_workload'
```

Result:

- Remote workspace directory created

### 10. First attempt to sync the workload code with `rsync`

Command:

```bash
rsync -az --delete \
  --exclude '.git' \
  --exclude 'record' \
  /Users/yocha/workspace/pingcap/pov_projs/chainscope_workload/sysbench_dex_loadgen/ \
  ubuntu@13.228.30.238:/home/ubuntu/chainscope_workload/sysbench_dex_loadgen/
```

Result:

- Failed because the first `rsync` attempt did not include the SSH key
- Error: `Permission denied (publickey)`

### 11. Retry code sync with the SSH key

Command:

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

Result:

- Sync completed successfully
- Verified presence of:
  - `~/chainscope_workload/sysbench_dex_loadgen/run.sh`
  - `~/chainscope_workload/sysbench_dex_loadgen/run_live.lua`
  - `~/chainscope_workload/sysbench_dex_loadgen/lib/`

### 12. Write the first version of the live workload env file

Command:

```bash
cat <<'EOF' | ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'cat > /home/ubuntu/chainscope_workload/chainscope-live.env && chmod 600 /home/ubuntu/chainscope_workload/chainscope-live.env'
MYSQL_HOST=gateway01.ap-southeast-1.prod.aws.tidbcloud.com
MYSQL_PORT=4000
MYSQL_USER=2oigyvpwJeAiKAo.root
MYSQL_PASSWORD=***
MYSQL_DB=chainscope_formal
MYSQL_SSL=on
MYSQL_IGNORE_ERRORS=2013,2006,1205,1213,1105,9004
PROFILE=validation
TOKEN_COUNT=5000
POOL_COUNT=5000
WALLET_COUNT=25000
HISTORY_HOURS=720
THREADS=4
REPORT_INTERVAL=30
CHUNK_SECONDS=3600
WRITE_RATIO=70
LIVE_BATCH_SIZE=100
LIVE_SWAP_INSERTS_PER_SEC=8
LIVE_SWAP_RETENTION=10000000
LIVE_SWAP_RETENTION_SLACK=50000
LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC=60
LIVE_CANDLE_ACTIVE_POOL_COUNT=250
LIVE_CANDLE_REFRESH_INTERVAL_SEC=300
LIVE_POOL_STATS_REFRESH_INTERVAL_SEC=30
LIVE_EVENT_REFRESH_INTERVAL_SEC=60
LIVE_EVENT_BATCH_MIN=5
LIVE_EVENT_BATCH_MAX=10
READ_POOL_DETAIL_WEIGHT=25
READ_TRENDING_WEIGHT=35
READ_CANDLES_WEIGHT=20
READ_SEARCH_WEIGHT=10
READ_AGGREGATION_WEIGHT=10
EOF
```

Result:

- Initial env file created with `chmod 600`
- This version used `MYSQL_SSL=on`

### 13. Write the live supervisor script

Command:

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
      --threads="$THREADS" \
      --report-interval="$REPORT_INTERVAL" \
      --time="$CHUNK_SECONDS" \
      --write-ratio="$WRITE_RATIO" \
      --live-batch-size="$LIVE_BATCH_SIZE" \
      --live-swap-inserts-per-sec="$LIVE_SWAP_INSERTS_PER_SEC" \
      --live-swap-retention="$LIVE_SWAP_RETENTION" \
      --live-swap-retention-slack="$LIVE_SWAP_RETENTION_SLACK" \
      --live-swap-retention-check-interval-sec="$LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC" \
      --live-candle-active-pool-count="$LIVE_CANDLE_ACTIVE_POOL_COUNT" \
      --live-candle-refresh-interval-sec="$LIVE_CANDLE_REFRESH_INTERVAL_SEC" \
      --live-pool-stats-refresh-interval-sec="$LIVE_POOL_STATS_REFRESH_INTERVAL_SEC" \
      --live-event-refresh-interval-sec="$LIVE_EVENT_REFRESH_INTERVAL_SEC" \
      --live-event-batch-min="$LIVE_EVENT_BATCH_MIN" \
      --live-event-batch-max="$LIVE_EVENT_BATCH_MAX" \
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

Result:

- Supervisor script created
- It loops forever, restarts each live chunk after exit, and appends logs to `~/chainscope_workload/logs/`

### 14. Create the `systemd` unit for the workload

Command:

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

Result:

- `chainscope-live.service` unit file created

### 15. Validate the env file, supervisor script, and unit definition

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'ls -l /home/ubuntu/chainscope_workload/chainscope-live.env /home/ubuntu/chainscope_workload/run_live_supervisor.sh && \
   bash -n /home/ubuntu/chainscope_workload/run_live_supervisor.sh && \
   sudo systemd-analyze verify /etc/systemd/system/chainscope-live.service'
```

Result:

- Env file and script permissions looked correct
- `bash -n` passed for the supervisor script
- `systemd-analyze verify` did not block startup

### 16. First start of the workload service

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl daemon-reload && sudo systemctl enable --now chainscope-live.service && \
   sleep 5 && sudo systemctl --no-pager --full status chainscope-live.service'
```

Result:

- Service started, but the live chunk failed immediately
- Error in `live-2026-04-13.log`:
  - `error 2026: SSL connection error: SSL_CTX_set_default_verify_paths failed`

### 17. Validate direct `sysbench` SSL behavior

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'cd /home/ubuntu/chainscope_workload/sysbench_dex_loadgen && \
   SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
   SSL_CERT_DIR=/etc/ssl/certs \
   timeout 30s sysbench run_live.lua ... --mysql-ssl=on ... run'
```

Result:

- Still failed with:
  - `error 2026: SSL connection error: SSL_CTX_set_default_verify_paths failed`
- Explicit `SSL_CERT_FILE` and `SSL_CERT_DIR` did not fix the `sysbench` client TLS initialization bug

### 18. Attempt a local `stunnel` TLS proxy

Commands:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo apt-get install -y stunnel4 >/tmp/apt-install-stunnel4.log 2>&1 && tail -n 40 /tmp/apt-install-stunnel4.log'
```

```bash
cat <<'EOF' | ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo tee /etc/stunnel/chainscope-mysql.conf >/dev/null'
foreground = yes
client = yes
pid =
debug = notice
output = /var/log/stunnel4/chainscope-mysql.log

[chainscope-mysql]
accept = 127.0.0.1:4400
connect = gateway01.ap-southeast-1.prod.aws.tidbcloud.com:4000
CAfile = /etc/ssl/certs/ca-certificates.crt
verifyChain = yes
checkHost = gateway01.ap-southeast-1.prod.aws.tidbcloud.com
EOF
```

```bash
cat <<'EOF' | ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo tee /etc/systemd/system/chainscope-mysql-tls-proxy.service >/dev/null'
[Unit]
Description=Chainscope MySQL TLS proxy via stunnel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/stunnel /etc/stunnel/chainscope-mysql.conf
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
```

Result:

- `stunnel4` installed
- First config write failed because `/etc/stunnel/` did not exist yet
- After creating `/etc/stunnel/`, the proxy service started and listened on `127.0.0.1:4400`
- But the proxy approach failed at runtime

Observed stunnel error:

- `SSL_connect ... wrong version number`

Conclusion:

- TiDB Cloud MySQL on port `4000` is not an implicit-TLS socket
- It uses the MySQL protocol handshake and then upgrades to TLS
- Raw `stunnel` in front of it is not protocol-compatible for this use case

### 19. Validate direct insecure MySQL transport as a control case

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments --ssl-mode=DISABLED -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com -P 4000 \
    -u "2oigyvpwJeAiKAo.root" -p"***" -D chainscope_formal \
    -e "SELECT NOW() AS now_ts, DATABASE() AS db_name;"'
```

Result:

- Rejected by TiDB Cloud
- Error:
  - `ERROR 1105 (HY000): Connections using insecure transport are prohibited`

### 20. Discover the working direct path for `sysbench`

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'cd /home/ubuntu/chainscope_workload/sysbench_dex_loadgen && \
   sysbench run_live.lua \
     --mysql-host=gateway01.ap-southeast-1.prod.aws.tidbcloud.com \
     --mysql-port=4000 \
     --mysql-user="2oigyvpwJeAiKAo.root" \
     --mysql-password="***" \
     --mysql-db=chainscope_formal \
     --mysql-ssl=off \
     --mysql-ignore-errors=2013,2006,1205,1213,1105,9004 \
     --profile=validation \
     --token-count=5000 \
     --pool-count=5000 \
     --wallet-count=25000 \
     --history-hours=720 \
     --threads=1 \
     --report-interval=2 \
     --time=5 \
     --events=1000000 \
     --write-ratio=70 \
     --live-swap-inserts-per-sec=8 \
     --live-swap-retention=10000000 \
     --live-swap-retention-slack=50000 \
     --live-swap-retention-check-interval-sec=60 \
     --live-candle-active-pool-count=250 \
     --live-candle-refresh-interval-sec=300 \
     --live-pool-stats-refresh-interval-sec=30 \
     --live-event-refresh-interval-sec=60 \
     --live-event-batch-min=5 \
     --live-event-batch-max=10 \
     --read-pool-detail-weight=25 \
     --read-trending-weight=35 \
     --read-candles-weight=20 \
     --read-search-weight=10 \
     --read-aggregation-weight=10 \
     run'
```

Result:

- `sysbench` successfully initialized worker threads and entered the event loop
- This path avoided the `SSL_CTX_set_default_verify_paths` crash seen with `--mysql-ssl=on`
- Practical conclusion:
  - `sysbench` can run successfully against this TiDB Cloud endpoint with `--mysql-ssl=off`
  - the corresponding MySQL client behavior is not identical to `mysql --ssl-mode=DISABLED`

### 21. Rewrite the env file to use the working `sysbench` connection mode

Command:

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
WALLET_COUNT=25000
HISTORY_HOURS=720
THREADS=4
REPORT_INTERVAL=10
CHUNK_SECONDS=3600
WRITE_RATIO=70
LIVE_BATCH_SIZE=100
LIVE_SWAP_INSERTS_PER_SEC=8
LIVE_SWAP_RETENTION=10000000
LIVE_SWAP_RETENTION_SLACK=50000
LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC=60
LIVE_CANDLE_ACTIVE_POOL_COUNT=250
LIVE_CANDLE_REFRESH_INTERVAL_SEC=300
LIVE_POOL_STATS_REFRESH_INTERVAL_SEC=30
LIVE_EVENT_REFRESH_INTERVAL_SEC=60
LIVE_EVENT_BATCH_MIN=5
LIVE_EVENT_BATCH_MAX=10
READ_POOL_DETAIL_WEIGHT=25
READ_TRENDING_WEIGHT=35
READ_CANDLES_WEIGHT=20
READ_SEARCH_WEIGHT=10
READ_AGGREGATION_WEIGHT=10
EOF
```

Result:

- Env file rewritten to the working direct-connection mode
- `REPORT_INTERVAL` lowered to `10s` for easier live observation

### 22. Restart the workload service with the working config

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl restart chainscope-live.service && sleep 5 && sudo systemctl --no-pager --full status chainscope-live.service'
```

Result:

- Service restarted
- One transient supervisor restart occurred during the env-file rewrite window:
  - `/home/ubuntu/chainscope_workload/run_live_supervisor.sh: line 16: MYSQL_HOST: unbound variable`
- After the env file settled, the service began running normally

### 23. Observe stable live throughput from the service log

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'tail -n 120 /home/ubuntu/chainscope_workload/logs/live-$(date +%F).log'
```

Result:

- Stable log output observed from the currently running live chunk
- Example runtime metrics from the service:
  - `[ 10s ] thds: 4 tps: 1546.36 qps: 460.23 ... err/s: 0.00`
  - `[ 20s ] thds: 4 tps: 1665.00 qps: 491.20 ... err/s: 0.00`
  - `[ 30s ] thds: 4 tps: 1454.10 qps: 429.20 ... err/s: 0.00`
  - `[ 40s ] thds: 4 tps: 1414.50 qps: 417.40 ... err/s: 0.00`
  - `[ 50s ] thds: 4 tps: 1430.30 qps: 417.50 ... err/s: 0.00`
  - `[ 60s ] thds: 4 tps: 1383.00 qps: 411.20 ... err/s: 0.00`
  - `[ 70s ] thds: 4 tps: 1398.71 qps: 416.00 ... err/s: 0.00`

Interpretation:

- The live workload is now continuously running
- The service is no longer failing on startup
- The workload is producing sustained read/write activity with zero observed `err/s` in the sampled window

### 24. Clean up the temporary TLS proxy

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl disable --now chainscope-mysql-tls-proxy.service || true'
```

Result:

- The temporary proxy service was disabled and stopped
- Final live workload path uses the working direct `sysbench` connection mode

### 25. Confirm active workload processes

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'ps -ef | grep -E "run_live|sysbench|run_live_supervisor" | grep -v grep'
```

Result:

- Active long-running processes:
  - `/bin/bash /home/ubuntu/chainscope_workload/run_live_supervisor.sh`
  - `sysbench ... run_live.lua ... --threads=4 ... --time=3600 ...`

## Final Runtime Shape

- Service name: `chainscope-live.service`
- Remote supervisor:
  - `/home/ubuntu/chainscope_workload/run_live_supervisor.sh`
- Remote env file:
  - `/home/ubuntu/chainscope_workload/chainscope-live.env`
- Log file:
  - `/home/ubuntu/chainscope_workload/logs/live-2026-04-13.log`
- Current live tuning:
  - `threads=4`
  - `write-ratio=70`
  - `live-swap-inserts-per-sec=8`
  - `live-swap-retention=10000000`
  - `live-candle-active-pool-count=250`
  - `live-pool-stats-refresh-interval-sec=30`
  - `live-event-refresh-interval-sec=60`
  - `read mix = 35 screener / 25 detail / 20 candles / 10 search / 10 aggregation`

## Follow-Up Observation

Date: 2026-04-13
Purpose: confirm whether the workload is still running and whether its runtime profile still matches the intended traffic characteristics

### 26. Check service, process, and latest log state

Commands:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl --no-pager --full status chainscope-live.service'
```

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'ps -ef | grep -E "run_live|sysbench|run_live_supervisor" | grep -v grep'
```

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'tail -n 80 /home/ubuntu/chainscope_workload/logs/live-$(date +%F).log'
```

Results:

- `chainscope-live.service` is still `active (running)`
- The supervisor process is still alive:
  - `/bin/bash /home/ubuntu/chainscope_workload/run_live_supervisor.sh`
- One `sysbench run_live.lua` worker process is active under the supervisor
- The previous 1-hour chunk completed normally:
  - `1000000` events
  - `296613` SQL queries
  - `3704` writes
  - `ignored errors: 1`
  - `reconnects: 5`
  - exit marker:
    - `==== 2026-04-13T15:53:22+00:00 live chunk exited rc=0 ====`
- A new chunk started automatically afterward:
  - `==== 2026-04-13T15:53:27+00:00 starting live chunk ====`

### 27. Check database-side live query behavior

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com -P 4000 \
    -u "2oigyvpwJeAiKAo.root" -p"***" -D chainscope_formal \
    -e "SHOW PROCESSLIST;"'
```

Results:

- The database showed long-running `REPLACE INTO pool_stats_live ...` statements from the live workload
- This confirms the live writer is still issuing the periodic bulk `pool_stats_live` refresh
- It also shows that `pool_stats_live` refresh is currently one of the heavier live sub-stages

### 28. Runtime characteristic assessment

Observed sysbench log examples for the new chunk:

- `[ 10s ] thds: 4 tps: 592.91 qps: 180.97 (r/w/o: 177.57/3.40/0.00) err/s: 0.00`
- `[ 20s ] thds: 4 tps: 623.70 qps: 184.70 (r/w/o: 181.70/3.00/0.00) err/s: 0.00`
- `[ 30s ] thds: 4 tps: 580.00 qps: 177.60 (r/w/o: 174.60/3.00/0.00) err/s: 0.00`

Assessment:

- The workload is still running normally
- Automatic chunk rollover is working
- Error handling is working in practice:
  - no sustained error spike in the sampled window
  - the previous chunk completed and the next chunk resumed automatically
- However, the *actual SQL statement mix* is more read-heavy than the intended `70/30` target

Reason:

- The current implementation uses a `70/30` dispatcher at the event-selection level
- But write-side work is time-scheduled:
  - swap inserts only happen when their due budget is reached
  - `pool_stats_live`, `price_history`, and `defi_events` only run on periodic intervals
- As a result, many write-selected events do not emit a SQL write immediately, while read-selected events usually emit one query each

Conclusion:

- Status: healthy and continuously running
- Requirement fit:
  - continuous execution: yes
  - ignore/recover from transient errors: yes in observed runtime
  - approximate live DEX shape: yes
  - actual SQL-layer `70% write / 30% read`: not fully met by the current implementation

## Follow-Up Fixes

Date: 2026-04-13
Purpose: bring the *actual SQL mix* closer to the intended `70/30` write/read split while preserving swap retention behavior

### 29. Check the current table-size baseline before changing retention behavior

Commands:

```bash
mysql --comments -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com -P 4000 \
  -u "2oigyvpwJeAiKAo.root" -p"***" -D chainscope_formal \
  -Nse "SELECT table_name, table_rows
        FROM information_schema.tables
        WHERE table_schema='chainscope_formal'
          AND table_name IN ('swap_transactions','pool_stats_live');"
```

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com -P 4000 \
    -u "2oigyvpwJeAiKAo.root" -p"***" -D chainscope_formal \
    -Nse "SELECT table_name, table_rows
          FROM information_schema.tables
          WHERE table_schema=\"chainscope_formal\"
            AND table_name IN (\"swap_transactions\",\"pool_stats_live\");"'
```

Results:

- `swap_transactions`: about `866,878,721` rows
- `pool_stats_live`: about `129,731` rows
- Important operational note:
  - rolling delete is still configured to target `~10M` rows with `50k` slack
  - but the current table baseline is already far above that target
  - therefore the live workload can only prune toward the target gradually unless a separate one-time bulk trim is run

### 30. Sync the first live-ratio and safe-retention patch to the EC2

Commands:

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

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'grep -n "LIVE_SWAP_RETENTION_DELETE_BATCH_SIZE\|MYSQL_IGNORE_ERRORS" /home/ubuntu/chainscope_workload/chainscope-live.env && \
   grep -n "live-swap-retention-delete-batch-size" /home/ubuntu/chainscope_workload/run_live_supervisor.sh && \
   sed -n "855,875p" /home/ubuntu/chainscope_workload/sysbench_dex_loadgen/lib/derive.lua'
```

Results:

- Remote env now includes `LIVE_SWAP_RETENTION_DELETE_BATCH_SIZE=50000`
- Remote supervisor now passes `--live-swap-retention-delete-batch-size="$LIVE_SWAP_RETENTION_DELETE_BATCH_SIZE"`
- Remote `derive.lua` now uses:
  - `DELETE FROM swap_transactions ORDER BY timestamp ASC, generation_key ASC LIMIT <batch>`
- This removed the previous huge in-memory retention query shape:
  - old shape used `DELETE ... JOIN (SELECT ... LIMIT 8568663xx)`
  - that old shape was the source of TiDB error `8175`

### 31. Restart and observe the remaining no-op event burn problem

Commands:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl restart chainscope-live.service && sleep 3 && sudo systemctl --no-pager --full status chainscope-live.service'
```

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'tail -n 120 /home/ubuntu/chainscope_workload/logs/live-$(date +%F).log'
```

Results:

- The large `8175` retention error stopped recurring after the safe delete patch
- However, a new behavior was observed:
  - the live workload could still burn through `1000000` sysbench events almost immediately
  - one chunk exited in about `4.6s` with only `25` SQL statements executed
- Root cause:
  - many loop iterations emitted no SQL
  - sysbench still counted those as events
  - so `--events=1000000` was exhausted long before the `--time=3600` chunk limit mattered

### 32. Sync the no-op event prevention patch and validate again

Commands:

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

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl restart chainscope-live.service && sleep 3 && sudo systemctl --no-pager --full status chainscope-live.service'
```

Results:

- The updated runtime added:
  - lightweight row-count estimation from `information_schema.tables`
  - delayed first retention check on startup
  - no-op write avoidance in the event scheduler
- The chunk now kept running instead of immediately failing on retention
- But with unlimited event rate, the actual SQL mix was still too read-heavy:
  - example log line:
    - `LIVE_STATEMENT_MIX thread=0 write=31 read=1470 write_ratio=2.07`

### 33. Reconfigure the live service to use explicit `--events=0` and `--rate=6`

Commands:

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
WALLET_COUNT=25000
HISTORY_HOURS=720
THREADS=4
REPORT_INTERVAL=10
CHUNK_SECONDS=3600
EVENTS=0
RATE=6
WRITE_RATIO=70
LIVE_BATCH_SIZE=100
LIVE_SWAP_INSERTS_PER_SEC=8
LIVE_SWAP_RETENTION=10000000
LIVE_SWAP_RETENTION_SLACK=50000
LIVE_SWAP_RETENTION_DELETE_BATCH_SIZE=50000
LIVE_SWAP_RETENTION_CHECK_INTERVAL_SEC=60
LIVE_CANDLE_ACTIVE_POOL_COUNT=250
LIVE_CANDLE_REFRESH_INTERVAL_SEC=300
LIVE_POOL_STATS_REFRESH_INTERVAL_SEC=30
LIVE_EVENT_REFRESH_INTERVAL_SEC=60
LIVE_EVENT_BATCH_MIN=5
LIVE_EVENT_BATCH_MAX=10
READ_POOL_DETAIL_WEIGHT=25
READ_TRENDING_WEIGHT=35
READ_CANDLES_WEIGHT=20
READ_SEARCH_WEIGHT=10
READ_AGGREGATION_WEIGHT=10
EOF
```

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
      --live-pool-stats-refresh-interval-sec="$LIVE_POOL_STATS_REFRESH_INTERVAL_SEC" \
      --live-event-refresh-interval-sec="$LIVE_EVENT_REFRESH_INTERVAL_SEC" \
      --live-event-batch-min="$LIVE_EVENT_BATCH_MIN" \
      --live-event-batch-max="$LIVE_EVENT_BATCH_MAX" \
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

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl restart chainscope-live.service && sleep 3 && sudo systemctl --no-pager --full status chainscope-live.service'
```

Results:

- One transient restart happened during the file rewrite window:
  - `/home/ubuntu/chainscope_workload/run_live_supervisor.sh: line 16: MYSQL_HOST: unbound variable`
- After the rewritten env file settled, the supervisor restarted cleanly
- `sysbench --help` on the EC2 confirmed support for:
  - `--events=N`
  - `--rate=N`
- This configuration prevents the live chunk from exhausting the default `1000000` event budget

### 34. Observe the stabilized rate-limited workload

Commands:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'tail -n 80 /home/ubuntu/chainscope_workload/logs/live-$(date +%F).log'
```

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'grep -n "LIVE_STATEMENT_MIX" /home/ubuntu/chainscope_workload/logs/live-$(date +%F).log | tail -n 10'
```

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'mysql --comments -h gateway01.ap-southeast-1.prod.aws.tidbcloud.com -P 4000 \
    -u "2oigyvpwJeAiKAo.root" -p"***" -D chainscope_formal -e "SHOW PROCESSLIST;"'
```

Results:

- Example steady-state sysbench samples after rate limiting:
  - `[ 10s ] ... qps: 7.60 (r/w/o: 4.20/3.30/0.10)`
  - `[ 20s ] ... qps: 6.40 (r/w/o: 2.70/3.70/0.00)`
  - `[ 40s ] ... qps: 6.60 (r/w/o: 3.10/3.50/0.00)`
  - `[ 70s ] ... qps: 7.00 (r/w/o: 3.80/3.20/0.00)`
- Example statement-mix log from the coordinator thread:
  - `LIVE_STATEMENT_MIX thread=0 write=27 read=14 write_ratio=65.85`
- Interpretation:
  - the live workload is no longer burning through empty events
  - the actual SQL mix is now materially closer to the intended `70/30` target
  - the service continues to run in long-lived chunks instead of exiting after a few seconds

## Updated Runtime Shape

- Service name: `chainscope-live.service`
- Remote supervisor:
  - `/home/ubuntu/chainscope_workload/run_live_supervisor.sh`
- Remote env file:
  - `/home/ubuntu/chainscope_workload/chainscope-live.env`
- Log file:
  - `/home/ubuntu/chainscope_workload/logs/live-2026-04-13.log`
- Current live tuning:
  - `threads=4`
  - `events=0`
  - `rate=6`
  - `write-ratio=70`
  - `live-swap-inserts-per-sec=8`
  - `live-swap-retention=10000000`
  - `live-swap-retention-slack=50000`
  - `live-swap-retention-delete-batch-size=50000`
  - `live-candle-active-pool-count=250`
  - `live-pool-stats-refresh-interval-sec=30`
  - `live-event-refresh-interval-sec=60`
  - `read mix = 35 screener / 25 detail / 20 candles / 10 search / 10 aggregation`

## Stop Action

Date: 2026-04-14
Purpose: stop the continuous live workload without removing the service definition or runtime files

### 35. Stop the live workload service

Command:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl stop chainscope-live.service'
```

### 36. Verify that the service and worker processes are gone

Commands:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl --no-pager --full status chainscope-live.service'
```

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'ps -ef | grep -E "run_live|sysbench|run_live_supervisor" | grep -v grep || true'
```

Results:

- `chainscope-live.service` is now `inactive (dead)`
- Stop time recorded by systemd:
  - `Tue 2026-04-14 00:56:14 UTC`
- The service stopped cleanly:
  - `chainscope-live.service: Deactivated successfully`
- No `run_live`, `sysbench`, or `run_live_supervisor` processes remained after the stop
- The service unit remains installed and enabled, so it can be started again later with:

```bash
ssh -i chainscope-deploy.pem -o StrictHostKeyChecking=no ubuntu@13.228.30.238 \
  'sudo systemctl start chainscope-live.service'
```
