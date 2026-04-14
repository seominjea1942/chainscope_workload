#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

package.preload["bit32"] = function()
  local bit32 = {}

  function bit32.band(a, b)
    return (a & b) & 0xFFFFFFFF
  end

  function bit32.bxor(a, b)
    return (a ~ b) & 0xFFFFFFFF
  end

  function bit32.bnot(a)
    return (~a) & 0xFFFFFFFF
  end

  function bit32.rshift(a, n)
    return (a >> n) & 0xFFFFFFFF
  end

  return bit32
end

local live_workload = require("live_workload")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local cfg = {
  write_ratio = 70,
  live_swap_inserts_per_sec = 8,
}

local cold_state = {
  write_statements = 0,
  read_statements = 0,
}
assert_same("write", live_workload.select_statement_path(cold_state, cfg), "cold start")

local one_write_state = {
  write_statements = 1,
  read_statements = 0,
}
assert_same("read", live_workload.select_statement_path(one_write_state, cfg), "one write no read")

local balanced_state = {
  write_statements = 7,
  read_statements = 3,
}
assert_same("write", live_workload.select_statement_path(balanced_state, cfg), "balanced ratio")

local read_behind_state = {
  write_statements = 7,
  read_statements = 2,
}
assert_same("read", live_workload.select_statement_path(read_behind_state, cfg), "read behind")

local no_write_due_state = {
  write_statements = 1,
  read_statements = 1,
  thread_count = 4,
  swap_fractional_carry = 0,
  last_swap_emit_at = 100,
  is_coordinator = false,
}
assert_same("read", live_workload.select_statement_path(no_write_due_state, cfg, 100), "no write due falls back to read")

local swap_due_state = {
  write_statements = 1,
  read_statements = 1,
  thread_count = 4,
  swap_fractional_carry = 0,
  last_swap_emit_at = 100,
  is_coordinator = false,
}
assert_same("write", live_workload.select_statement_path(swap_due_state, cfg, 101), "swap due stays write")

local tracking_state = {
  write_statements = 0,
  read_statements = 0,
}
live_workload.record_statement_counts(tracking_state, {write_statements = 2, read_statements = 0})
assert_same(2, tracking_state.write_statements, "tracked writes")
assert_same(0, tracking_state.read_statements, "tracked reads after write")
live_workload.record_statement_counts(tracking_state, {write_statements = 0, read_statements = 1})
assert_same(2, tracking_state.write_statements, "writes unchanged after read")
assert_same(1, tracking_state.read_statements, "tracked read count")

print("ok")
EOF
