#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local shard_prepare = require("shard_prepare")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local cfg = {
  phase = "shard-prepare",
  profile = "validation",
  run_id = "retry-batch-run",
  shard_count = 4,
  shard_id = 2,
  token_count = 64,
  pool_count = 96,
  hot_pool_count = 12,
  warm_pool_count = 24,
  swap_count = 40000,
  insert_batch_size = 30000,
}

local observed = {}
local reconnect_calls = 0
local swap_attempts = 0
local current_batch = nil
local next_claim_available = true

local counts = shard_prepare.run({name = "initial"}, cfg, {
  prepare_state = {
    ensure_run = function()
      return nil
    end,
    mark_shard = function(_, _, status)
      observed[#observed + 1] = "status:" .. tostring(status)
    end,
    acquire_append_shard_lease = function()
      observed[#observed + 1] = "lease:acquire"
      return { owner_id = "owner-1", lease_token = "lease-1" }
    end,
    release_append_shard_lease = function()
      observed[#observed + 1] = "lease:release"
    end,
    load_inflight_append_swap_batch = function()
      if current_batch then
        observed[#observed + 1] = string.format(
          "batch:inflight:%d:%d",
          tonumber(current_batch.batch_start_seq) or 0,
          tonumber(current_batch.batch_end_seq) or 0
        )
      else
        observed[#observed + 1] = "batch:inflight:none"
      end
      return current_batch
    end,
    claim_next_append_swap_batch = function(_, _, _, _, batch_size, initial_rng_state)
      observed[#observed + 1] = string.format(
        "batch:claim:%d:%d",
        tonumber(batch_size) or 0,
        tonumber(initial_rng_state) or 0
      )
      if not next_claim_available then
        return nil
      end
      next_claim_available = false
      current_batch = {
        batch_start_seq = 1,
        batch_end_seq = tonumber(batch_size) or 0,
        start_rng_state = tonumber(initial_rng_state) or 0,
        attempt = 1,
      }
      return current_batch
    end,
    shrink_append_swap_batch = function(_, _, _, batch, new_end_seq)
      current_batch = {
        batch_start_seq = tonumber(batch.batch_start_seq) or 0,
        batch_end_seq = tonumber(new_end_seq) or 0,
        start_rng_state = tonumber(batch.start_rng_state) or 0,
        attempt = (tonumber(batch.attempt) or 1) + 1,
      }
      observed[#observed + 1] = string.format(
        "batch:shrink:%d:%d",
        tonumber(current_batch.batch_start_seq) or 0,
        tonumber(current_batch.batch_end_seq) or 0
      )
      return current_batch
    end,
    mark_append_swap_batch_committed = function(_, _, _, batch, commit_mode, next_rng_state)
      observed[#observed + 1] = string.format(
        "batch:committed:%d:%d:%s:%d",
        tonumber(batch.batch_start_seq) or 0,
        tonumber(batch.batch_end_seq) or 0,
        tostring(commit_mode),
        tonumber(next_rng_state) or 0
      )
      current_batch = nil
    end,
    mark_append_swap_batch_indeterminate = function()
      error("indeterminate path should not be reached")
    end,
  },
  reconnect = function(_, active_cfg, err)
    reconnect_calls = reconnect_calls + 1
    observed[#observed + 1] = tostring(err)
    observed[#observed + 1] = "reconnect:" .. tostring(active_cfg.run_id)
    return {name = "retry-" .. tostring(reconnect_calls)}
  end,
  history = {
    load_pools_for_prepare = function()
      observed[#observed + 1] = "load_pools"
      return {
        { address = "pool-a" },
      }
    end,
    seed_price_history = function()
      observed[#observed + 1] = "seed_price_history"
      return 0
    end,
    plan_swap_batch = function(_, active_cfg)
      observed[#observed + 1] = string.format(
        "plan:%d:%d",
        tonumber(active_cfg._swap_resume_index) or 0,
        tonumber(active_cfg._swap_end_index) or 0
      )
      return {
        rows = {"(row-1)"},
        signatures = {"sig-1"},
        count = math.max(1, (tonumber(active_cfg._swap_end_index) or 0) - (tonumber(active_cfg._swap_resume_index) or 1) + 1),
        next_rng_state = 777,
        next_swap_index = (tonumber(active_cfg._swap_end_index) or 0) + 1,
      }
    end,
    count_existing_swap_signatures = function(_, signatures)
      observed[#observed + 1] = "count-existing:" .. tostring(#signatures)
      return 0
    end,
    seed_swaps = function(_, _, active_cfg)
      swap_attempts = swap_attempts + 1
      observed[#observed + 1] = string.format(
        "seed_swaps:%d:%d:%d",
        tonumber(active_cfg._swap_resume_index) or 0,
        tonumber(active_cfg._swap_end_index) or 0,
        tonumber(active_cfg.insert_batch_size) or 0
      )
      if swap_attempts == 1 then
        error("SQL error, errno = 2013, state = 'HY000': Lost connection to MySQL server during query")
      end
      return 5000, 777, 5001
    end,
  },
})

assert_same(2, swap_attempts, "swap_attempts")
assert_same(1, reconnect_calls, "reconnect_calls")
assert_same("status:running", observed[1], "event1")
assert_same("load_pools", observed[2], "event2")
assert_same("seed_price_history", observed[3], "event3")
assert_same("lease:acquire", observed[4], "event4")
assert_same("batch:claim:10000:209458", observed[6], "initial claim size")
assert_same("seed_swaps:1:10000:10000", observed[7], "first swap attempt")
assert(string.find(observed[8], "2013", 1, true), "retryable error should mention 2013")
assert_same("reconnect:retry-batch-run", observed[9], "reconnect marker")
assert_same("lease:acquire", observed[10], "lease reacquire")
assert_same("plan:1:10000", observed[11], "reconcile plan after error")
assert_same("count-existing:1", observed[12], "reconcile count after error")
assert_same("batch:shrink:1:5000", observed[13], "shrink marker")
assert_same("batch:inflight:1:5000", observed[14], "reloaded inflight batch")
assert_same("plan:1:5000", observed[15], "reconcile plan before retry")
assert_same("count-existing:1", observed[16], "reconcile count before retry")
assert_same("seed_swaps:1:5000:5000", observed[17], "second swap attempt")
assert_same("batch:committed:1:5000:direct:777", observed[18], "commit marker")
assert_same("batch:claim:5000:209458", observed[20], "final empty claim")
assert_same("lease:release", observed[21], "lease release")
assert_same("status:completed", observed[22], "completed marker")
assert_same(5000, counts.swap_count, "swap_count")

print("ok")
EOF
