#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

empty_pairs="$tmpdir/empty_pairs.json"
printf '%s\n' '[]' >"$empty_pairs"

seed_config="$tmpdir/seeds.json"
printf '%s\n' \
  '{' \
  '  "chain_id": "solana",' \
  '  "seeds": [' \
  '    {' \
  '      "symbol": "SEED",' \
  '      "address": "SeedMintQuote111111111111111111111111111111111111",' \
  '      "role": "quote",' \
  '      "required": true' \
  '    }' \
  '  ]' \
  '}' >"$seed_config"

set +e
validation_output="$(
  python3 snapshot_builder/build_snapshot.py \
    --output-dir "$tmpdir/output_validation" \
    --seed-config "$seed_config" \
    --max-depth 0 \
    --min-liquidity-usd 99999999 \
    --min-volume-24h-usd 99999999 \
    --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
    --fixture-dexscreener "$empty_pairs" \
    2>&1
)"
validation_status=$?
set -e

test "$validation_status" -ne 0
grep -q "snapshot validation failed: retained pool count must be > 0" <<<"$validation_output"

bad_pairs="$tmpdir/bad_pairs.json"
printf '%s\n' '{"pairs":[]}' >"$bad_pairs"

set +e
fetch_output="$(
  python3 snapshot_builder/build_snapshot.py \
    --output-dir "$tmpdir/output_fetch_failure" \
    --seed-config "$seed_config" \
    --max-depth 0 \
    --min-liquidity-usd 0 \
    --min-volume-24h-usd 0 \
    --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
    --fixture-dexscreener "$bad_pairs" \
    2>&1
)"
fetch_status=$?
set -e

test "$fetch_status" -ne 0
grep -q "invalid DexScreener pairs payload" <<<"$fetch_output"
test -f "$tmpdir/output_fetch_failure/raw/failed-dexscreener.json"
grep -q "invalid DexScreener pairs payload" "$tmpdir/output_fetch_failure/raw/failed-dexscreener.json"
