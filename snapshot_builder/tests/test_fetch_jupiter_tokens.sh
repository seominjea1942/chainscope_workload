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
  '      "symbol": "USDC",' \
  '      "address": "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v",' \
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

cmp "$tmpdir/output/raw/jupiter_tokens.json" snapshot_builder/tests/fixtures/jupiter_tokens.json

bad_jupiter="$tmpdir/bad_jupiter.json"
printf '%s\n' '{"tokens":[]}' >"$bad_jupiter"

set +e
error_output="$(
  python3 snapshot_builder/build_snapshot.py \
    --output-dir "$tmpdir/output_bad" \
    --seed-config "$seed_config" \
    --max-depth 0 \
    --min-liquidity-usd 0 \
    --min-volume-24h-usd 0 \
    --fixture-jupiter "$bad_jupiter" \
    --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_seed_pairs.json \
    2>&1
)"
status=$?
set -e

test "$status" -ne 0
grep -q "invalid Jupiter token payload" <<<"$error_output"
