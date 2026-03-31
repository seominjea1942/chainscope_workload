#!/usr/bin/env bash
set -euo pipefail

output="$(python3 snapshot_builder/build_snapshot.py --help 2>&1 || true)"

grep -q -- "--output-dir" <<<"$output"
grep -q -- "--seed-config" <<<"$output"
grep -q -- "--max-depth" <<<"$output"
grep -q -- "--min-liquidity-usd" <<<"$output"
grep -q -- "--min-volume-24h-usd" <<<"$output"
grep -q -- "--request-timeout-s" <<<"$output"
grep -q -- "--max-retries" <<<"$output"
grep -q -- "--fixture-jupiter" <<<"$output"
grep -q -- "--fixture-dexscreener" <<<"$output"
grep -q -- "--allow-jupiter-miss" <<<"$output"
