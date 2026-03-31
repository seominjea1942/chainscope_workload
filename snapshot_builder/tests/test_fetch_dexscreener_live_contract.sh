#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

seed_config="$tmpdir/seeds.json"
printf '%s\n' \
  '{' \
  '  "chain_id": "solana",' \
  '  "seeds": [' \
  '    {' \
  '      "symbol": "SOL",' \
  '      "address": "So11111111111111111111111111111111111111112",' \
  '      "role": "quote",' \
  '      "required": true' \
  '    }' \
  '  ]' \
  '}' >"$seed_config"

python3 snapshot_builder/build_snapshot.py \
  --output-dir "$tmpdir/output" \
  --seed-config "$seed_config" \
  --max-depth 0 \
  --min-liquidity-usd 0 \
  --min-volume-24h-usd 0 \
  --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
  --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_seed_pairs.json \
  >/dev/null

python3 - "$tmpdir/output/raw/dexscreener_seed_pairs.jsonl" snapshot_builder/tests/fixtures/dexscreener_seed_pairs.json <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    line = json.loads(fh.readline())
with open(sys.argv[2], "r", encoding="utf-8") as fh:
    fixture = json.load(fh)

assert line["response"] == fixture
assert line["token_address"] == "So11111111111111111111111111111111111111112"
PY

bad_pairs="$tmpdir/bad_pairs.json"
printf '%s\n' '{"pairs":[]}' >"$bad_pairs"

set +e
error_output="$(
  python3 snapshot_builder/build_snapshot.py \
    --output-dir "$tmpdir/output_bad" \
    --seed-config "$seed_config" \
    --max-depth 0 \
    --min-liquidity-usd 0 \
    --min-volume-24h-usd 0 \
    --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
    --fixture-dexscreener "$bad_pairs" \
    2>&1
)"
status=$?
set -e

test "$status" -ne 0
grep -q "invalid DexScreener pairs payload" <<<"$error_output"
