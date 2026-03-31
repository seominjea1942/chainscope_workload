#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

seed_address="SeedMintQuote111111111111111111111111111111111111"
alpha_address="MintAlpha11111111111111111111111111111111111111"
beta_address="MintBeta111111111111111111111111111111111111111"
gamma_address="MintGamma1111111111111111111111111111111111111"

seed_config="$tmpdir/seeds.json"
printf '%s\n' \
  '{' \
  '  "chain_id": "solana",' \
  '  "seeds": [' \
  '    {' \
  '      "symbol": "IGNORED_SYMBOL",' \
  "      \"address\": \"$seed_address\"," \
  '      "role": "quote",' \
  '      "required": true' \
  '    }' \
  '  ]' \
  '}' >"$seed_config"

python3 snapshot_builder/build_snapshot.py \
  --output-dir "$tmpdir/output" \
  --seed-config "$seed_config" \
  --max-depth 2 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 500 \
  --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
  --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_pairs \
  >/dev/null

test -f "$tmpdir/output/raw/dexscreener_seed_pairs.jsonl"
test -f "$tmpdir/output/raw/dexscreener_frontier_pairs.jsonl"

python3 - "$tmpdir/output/raw/dexscreener_seed_pairs.jsonl" "$tmpdir/output/raw/dexscreener_frontier_pairs.jsonl" "$seed_address" "$alpha_address" "$beta_address" "$gamma_address" <<'PY'
import json
import sys

seed_path, frontier_path, seed_address, alpha_address, beta_address, gamma_address = sys.argv[1:]

with open(seed_path, "r", encoding="utf-8") as fh:
    seed_records = [json.loads(line) for line in fh if line.strip()]
with open(frontier_path, "r", encoding="utf-8") as fh:
    frontier_records = [json.loads(line) for line in fh if line.strip()]

assert [record["token_address"] for record in seed_records] == [seed_address]

depth1 = [record["token_address"] for record in frontier_records if record["depth"] == 1]
depth2 = [record["token_address"] for record in frontier_records if record["depth"] == 2]

assert depth1 == [alpha_address, beta_address], depth1
assert depth2 == [gamma_address], depth2
PY
