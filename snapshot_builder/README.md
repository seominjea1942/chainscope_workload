# Snapshot Builder

`snapshot_builder/` builds a manual offline Solana DEX catalog snapshot from Jupiter and DexScreener.

The builder owns:

- source fetches from live HTTP or local fixtures
- raw artifact persistence under `output/raw/`
- normalized and distilled artifact emission in later phases
- a schema-versioned distilled contract for `sysbench_dex_loadgen`

The generator owns:

- loading `output/distilled/`
- offline seeding from the distilled contract
- synthetic expansion when imported coverage is below configured minimum targets

## Workflow

Build a fixture-backed snapshot for local validation:

```bash
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 2 \
  --min-liquidity-usd 10000 \
  --min-volume-24h-usd 5000 \
  --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
  --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_pairs
```

Build against live upstream APIs:

```bash
export JUPITER_BASE_URL="https://api.jup.ag"
export JUPITER_API_KEY="your-jupiter-api-key"

python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 2 \
  --min-liquidity-usd 10000 \
  --min-volume-24h-usd 5000
```

Then inspect the stable consumer contract:

```bash
ls snapshot_builder/output/distilled
cat snapshot_builder/output/distilled/manifest.json
```

For local fixture-backed tests, no API key is required.

## CLI

```bash
python3 snapshot_builder/build_snapshot.py \
  --output-dir snapshot_builder/output \
  --seed-config snapshot_builder/config/seeds.json \
  --max-depth 2 \
  --min-liquidity-usd 10000 \
  --min-volume-24h-usd 5000 \
  --request-timeout-s 20 \
  --max-retries 2
```

`--allow-jupiter-miss` softens Jupiter metadata failures into manifest warnings when DexScreener still yields a valid retained pool set.

## Output Layers

- `output/raw/`: repository-managed upstream responses and failure captures
- `output/normalized/`: project-owned JSONL records
- `output/distilled/`: stable generator-ready contract

The distilled contract is schema-versioned through `manifest.json` and is the only stable interface consumed by `sysbench_dex_loadgen`.

## Distilled Contract

`output/distilled/` contains:

- `catalog_tokens.json`
- `catalog_pools.json`
- `manifest.json`

`manifest.json` records:

- `schema_version`
- deterministic `generated_at`
- source list and seed tokens
- thresholds and builder arguments that affect output
- token and pool counts
- warning list
- file digests for the distilled payloads

## Validation Notes

- Failed upstream fetches or shape mismatches preserve `output/raw/failed-*.json`.
- `raw/` and `normalized/` are reproducibility artifacts.
- `distilled/` is the only stable contract for downstream seeding.
