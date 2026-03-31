# Solana DEX Catalog Snapshot Live Run

## Context

- Date: 2026-03-30
- Source mode: live Jupiter + live DexScreener
- Jupiter auth: `JUPITER_API_KEY` provided by user and injected as an environment variable
- Jupiter base URL: `https://api.jup.ag`

## Goal

Maximize retained Solana token and pool coverage while keeping the crawl bounded and stable for a basic Jupiter API key.

## Steps

### Step 1: Probe Depth 1

Command shape:

```bash
JUPITER_BASE_URL="https://api.jup.ag" \
JUPITER_API_KEY="***redacted***" \
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output/live-20260330-probe-depth1 \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 1 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 100 \
  --request-timeout-s 20 \
  --max-retries 3
```

Observed result:

- `tokens=132`
- `pools=829`
- `warnings=0`

Reasoning:

- Depth 1 already retained strong coverage.
- First frontier size remained bounded enough to justify a deeper run.

### Step 2: Expand To Depth 2

Command shape:

```bash
JUPITER_BASE_URL="https://api.jup.ag" \
JUPITER_API_KEY="***redacted***" \
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output/live-20260330-depth2-liq1000-vol100 \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 2 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 100 \
  --request-timeout-s 20 \
  --max-retries 3
```

Observed result:

- `tokens=191`
- `pools=1294`
- `warnings=0`

### Step 3: Expand To Depth 3

Command shape:

```bash
JUPITER_BASE_URL="https://api.jup.ag" \
JUPITER_API_KEY="***redacted***" \
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output/live-20260330-depth3-liq1000-vol100 \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 3 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 100 \
  --request-timeout-s 20 \
  --max-retries 3
```

Observed result:

- `tokens=239`
- `pools=1578`
- `warnings=0`

### Step 4: Final Bounded Run At Depth 4

Command shape:

```bash
JUPITER_BASE_URL="https://api.jup.ag" \
JUPITER_API_KEY="***redacted***" \
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output/live-20260330-depth4-liq1000-vol100 \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 4 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 100 \
  --request-timeout-s 20 \
  --max-retries 3
```

Observed result:

- `tokens=273`
- `pools=1932`
- `warnings=0`

### Step 5: Extended Crawl To Depth 7

Command shape:

```bash
JUPITER_BASE_URL="https://api.jup.ag" \
JUPITER_API_KEY="***redacted***" \
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output/live-20260330-depth7-liq1000-vol100 \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 7 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 100 \
  --request-timeout-s 20 \
  --max-retries 3
```

Observed result:

- `tokens=286`
- `pools=2148`
- `warnings=0`

## Final Artifact

Final retained snapshot directory:

- `snapshot_builder/output/live-20260330-depth7-liq1000-vol100`

Key files:

- `snapshot_builder/output/live-20260330-depth7-liq1000-vol100/raw/`
- `snapshot_builder/output/live-20260330-depth7-liq1000-vol100/normalized/`
- `snapshot_builder/output/live-20260330-depth7-liq1000-vol100/distilled/catalog_tokens.json`
- `snapshot_builder/output/live-20260330-depth7-liq1000-vol100/distilled/catalog_pools.json`
- `snapshot_builder/output/live-20260330-depth7-liq1000-vol100/distilled/manifest.json`

## Notes

- No `failed-*` raw artifacts were produced during the final run.
- The crawl remained bounded by `max-depth=7`.
- Lower thresholds or deeper expansion may discover more coverage, but they shift the job toward an open-ended market graph crawl rather than a bounded manual snapshot refresh.
