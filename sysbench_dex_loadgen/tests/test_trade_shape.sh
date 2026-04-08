#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

lua <<'EOF' >"$tmpdir/result.txt"
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local trade_shape = require("trade_shape")

local buys, sells = trade_shape.organic_count_split(1024, 0.50, "pool:alpha", 20260408)
assert(buys + sells == 1024)
assert(buys ~= math.floor(1024 * 0.50), "split should not use the old direct floor path")

local repeat_buys, repeat_sells = trade_shape.organic_count_split(1024, 0.50, "pool:alpha", 20260408)
assert(buys == repeat_buys and sells == repeat_sells, "fixed seed path must be stable")

local other_buys, other_sells = trade_shape.organic_count_split(1024, 0.50, "pool:beta", 20260408)
assert(other_buys + other_sells == 1024)
assert(other_buys ~= buys or other_sells ~= sells, "different salts should change the split")

print("ok")
EOF

grep -q '^ok$' "$tmpdir/result.txt"
