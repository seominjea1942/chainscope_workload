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

bad_jupiter="$tmpdir/bad_jupiter.json"
printf '%s\n' '{"tokens":[]}' >"$bad_jupiter"

python3 snapshot_builder/build_snapshot.py \
  --output-dir "$tmpdir/output" \
  --seed-config "$seed_config" \
  --max-depth 0 \
  --min-liquidity-usd 0 \
  --min-volume-24h-usd 0 \
  --fixture-jupiter "$bad_jupiter" \
  --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_seed_pairs.json \
  --allow-jupiter-miss \
  >/dev/null

test -f "$tmpdir/output/raw/failed-jupiter.json"

python3 - "$tmpdir/output/distilled/manifest.json" "$tmpdir/output/distilled/catalog_tokens.json" <<'PY'
import json
import sys

manifest = json.load(open(sys.argv[1], "r", encoding="utf-8"))
tokens = json.load(open(sys.argv[2], "r", encoding="utf-8"))

assert manifest["warnings"], manifest
assert any("Jupiter metadata unavailable" in warning for warning in manifest["warnings"])
assert any(token["address"] == "So11111111111111111111111111111111111111112" for token in tokens)
PY
