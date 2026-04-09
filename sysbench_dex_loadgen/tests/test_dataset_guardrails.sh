#!/usr/bin/env bash
set -euo pipefail

lua <<'LUA'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local guardrails = require("dataset_guardrails")

assert(guardrails.normalize_dex_name("jupiter") == "Jupiter")
assert(guardrails.normalize_dex_name("JUPITER") == "Jupiter")
assert(guardrails.normalize_dex_name("Jupiter") == "Jupiter")
assert(guardrails.normalize_dex_name(" openbook-v2 ") == "Openbook-v2")
assert(guardrails.normalize_dex_name(nil, "drift") == "Drift")
assert(guardrails.normalize_dex_name("raydium") == "Raydium")
LUA
