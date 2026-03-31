#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

seed_address="SeedMintQuote111111111111111111111111111111111111"

seed_config="$tmpdir/seeds.json"
printf '%s\n' \
  '{' \
  '  "chain_id": "solana",' \
  '  "seeds": [' \
  '    {' \
  '      "symbol": "SEED",' \
  "      \"address\": \"$seed_address\"," \
  '      "role": "quote",' \
  '      "required": true' \
  '    }' \
  '  ]' \
  '}' >"$seed_config"

fixed_snapshot_at="2026-01-01T00:00:00Z"

python3 snapshot_builder/build_snapshot.py \
  --output-dir "$tmpdir/output_a" \
  --seed-config "$seed_config" \
  --max-depth 2 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 500 \
  --snapshot-at "$fixed_snapshot_at" \
  --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
  --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_pairs \
  >/dev/null

python3 snapshot_builder/build_snapshot.py \
  --output-dir "$tmpdir/output_b" \
  --seed-config "$seed_config" \
  --max-depth 2 \
  --min-liquidity-usd 1000 \
  --min-volume-24h-usd 500 \
  --snapshot-at "$fixed_snapshot_at" \
  --fixture-jupiter snapshot_builder/tests/fixtures/jupiter_tokens.json \
  --fixture-dexscreener snapshot_builder/tests/fixtures/dexscreener_pairs \
  >/dev/null

cmp "$tmpdir/output_a/distilled/catalog_tokens.json" "$tmpdir/output_b/distilled/catalog_tokens.json"
cmp "$tmpdir/output_a/distilled/catalog_pools.json" "$tmpdir/output_b/distilled/catalog_pools.json"
cmp "$tmpdir/output_a/distilled/manifest.json" "$tmpdir/output_b/distilled/manifest.json"

python3 - "$tmpdir/output_a" snapshot_builder/tests/fixtures/expected_manifest_keys.txt <<'PY'
import json
import pathlib
import sys

output_root = pathlib.Path(sys.argv[1])
expected_keys_path = pathlib.Path(sys.argv[2])

tokens = json.loads((output_root / "distilled" / "catalog_tokens.json").read_text())
pools = json.loads((output_root / "distilled" / "catalog_pools.json").read_text())
manifest = json.loads((output_root / "distilled" / "manifest.json").read_text())

assert tokens == sorted(tokens, key=lambda item: item["address"])
assert pools == sorted(pools, key=lambda item: item["address"])

expected_token_fields = {
    "address",
    "symbol",
    "name",
    "chain_id",
    "tier",
    "is_quote",
    "price_seed_usd",
    "source_tags",
    "snapshot_at",
}
expected_pool_fields = {
    "address",
    "token_base_address",
    "token_quote_address",
    "price_usd",
    "liquidity_usd",
    "volume_24h_usd",
    "heat_score",
    "volatility_score",
    "age_hours",
    "numeric_seed",
    "dex_id",
    "source_tags",
    "snapshot_at",
}

for token in tokens:
    assert expected_token_fields.issubset(token), token
for pool in pools:
    assert expected_pool_fields.issubset(pool), pool

token_addresses = {token["address"] for token in tokens}
for pool in pools:
    assert pool["token_base_address"] in token_addresses
    assert pool["token_quote_address"] in token_addresses

assert "SeedMintQuote111111111111111111111111111111111111" in token_addresses
assert manifest["counts"]["tokens"] == len(tokens)
assert manifest["counts"]["pools"] == len(pools)
assert manifest["schema_version"] == "solana-dex-catalog.v1"

expected_keys = expected_keys_path.read_text().splitlines()
assert sorted(manifest) == expected_keys, sorted(manifest)
PY
