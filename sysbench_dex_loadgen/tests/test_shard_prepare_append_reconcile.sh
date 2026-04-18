#!/usr/bin/env bash
set -euo pipefail

lua <<'EOF'
package.path = "sysbench_dex_loadgen/?.lua;sysbench_dex_loadgen/lib/?.lua;" .. package.path

local shard_prepare = require("shard_prepare")

local function assert_same(expected, actual, label)
  assert(expected == actual, string.format("%s mismatch: expected=%s actual=%s", label, tostring(expected), tostring(actual)))
end

local function base_cfg()
  return {
    phase = "shard-prepare",
    profile = "validation",
    run_id = "append-reconcile-run",
    shard_count = 4,
    shard_id = 1,
    token_count = 64,
    pool_count = 96,
    hot_pool_count = 12,
    warm_pool_count = 24,
    swap_count = 16,
    wallet_count = 16,
    history_hours = 6,
    candle_interval_min = 5,
    insert_batch_size = 4,
  }
end

local function run_case(name, existing_count)
  local calls = {}
  local inflight_available = true
  local committed = false

  local ok, result = pcall(function()
    return shard_prepare.run({}, base_cfg(), {
      prepare_state = {
        ensure_run = function()
          return nil
        end,
        mark_shard = function(_, _, status)
          calls[#calls + 1] = "status:" .. status
        end,
        acquire_append_shard_lease = function()
          calls[#calls + 1] = "lease:acquire"
          return { owner_id = "owner-1", lease_token = "lease-1" }
        end,
        release_append_shard_lease = function()
          calls[#calls + 1] = "lease:release"
        end,
        load_inflight_append_swap_batch = function()
          calls[#calls + 1] = "batch:load-inflight"
          if committed or not inflight_available then
            return nil
          end
          inflight_available = false
          return {
            batch_start_seq = 1,
            batch_end_seq = 4,
            start_rng_state = 111,
            attempt = 1,
          }
        end,
        mark_append_swap_batch_committed = function(_, _, _, batch, commit_mode, next_rng_state)
          committed = true
          calls[#calls + 1] = string.format(
            "batch:committed:%d:%d:%s:%d",
            tonumber(batch.batch_start_seq) or 0,
            tonumber(batch.batch_end_seq) or 0,
            tostring(commit_mode),
            tonumber(next_rng_state) or 0
          )
        end,
        mark_append_swap_batch_indeterminate = function(_, _, _, batch)
          committed = true
          calls[#calls + 1] = string.format(
            "batch:indeterminate:%d:%d",
            tonumber(batch.batch_start_seq) or 0,
            tonumber(batch.batch_end_seq) or 0
          )
        end,
        claim_next_append_swap_batch = function()
          calls[#calls + 1] = "batch:claim-next"
          return nil
        end,
      },
      history = {
        load_pools_for_prepare = function()
          calls[#calls + 1] = "load_pools"
          return {
            { address = "pool-a" },
          }
        end,
        seed_price_history = function()
          calls[#calls + 1] = "seed_price_history"
          return 0
        end,
        plan_swap_batch = function(_, active_cfg)
          calls[#calls + 1] = string.format(
            "plan:%d:%d:%d",
            tonumber(active_cfg._swap_resume_index) or 0,
            tonumber(active_cfg._swap_end_index) or 0,
            tonumber(active_cfg._swap_resume_rng_state) or 0
          )
          return {
            rows = {
              "(row-1)",
              "(row-2)",
              "(row-3)",
              "(row-4)",
            },
            signatures = {
              "sig-1",
              "sig-2",
              "sig-3",
              "sig-4",
            },
            count = 4,
            next_rng_state = 444,
            next_swap_index = 5,
          }
        end,
        count_existing_swap_signatures = function(_, signatures)
          calls[#calls + 1] = "count-existing:" .. tostring(#signatures)
          return existing_count
        end,
        seed_swaps = function(_, _, active_cfg)
          calls[#calls + 1] = string.format(
            "seed_swaps:%d:%d:%d",
            tonumber(active_cfg._swap_resume_index) or 0,
            tonumber(active_cfg._swap_end_index) or 0,
            tonumber(active_cfg._swap_resume_rng_state) or 0
          )
          return 4, 444, 5
        end,
      },
    })
  end)

  if name == "all" then
    assert(ok, "all-existing path should succeed")
    assert_same(0, result.price_history_count, "all-existing price_history_count")
    assert_same(0, result.swap_count, "all-existing swap_count")
    assert_same("status:running", calls[1], "all call1")
    assert_same("load_pools", calls[2], "all call2")
    assert_same("seed_price_history", calls[3], "all call3")
    assert_same("lease:acquire", calls[4], "all call4")
    assert_same("batch:load-inflight", calls[5], "all call5")
    assert_same("plan:1:4:111", calls[6], "all call6")
    assert_same("count-existing:4", calls[7], "all call7")
    assert_same("batch:committed:1:4:reconciled:444", calls[8], "all call8")
    assert_same("batch:load-inflight", calls[9], "all call9")
    assert_same("batch:claim-next", calls[10], "all call10")
    assert_same("lease:release", calls[11], "all call11")
    assert_same("status:completed", calls[12], "all call12")
    return
  end

  if name == "none" then
    assert(ok, "none-existing path should succeed")
    assert_same(4, result.swap_count, "none-existing swap_count")
    assert_same("count-existing:4", calls[7], "none call7")
    assert_same("seed_swaps:1:4:111", calls[8], "none call8")
    assert_same("batch:committed:1:4:direct:444", calls[9], "none call9")
    assert_same("batch:load-inflight", calls[10], "none call10")
    assert_same("batch:claim-next", calls[11], "none call11")
    assert_same("lease:release", calls[12], "none call12")
    assert_same("status:completed", calls[13], "none call13")
    return
  end

  assert(not ok, "partial-existing path should fail")
  assert(string.find(tostring(result), "indeterminate", 1, true) ~= nil, "partial error should mention indeterminate")
  assert_same("count-existing:4", calls[7], "partial call7")
  assert_same("batch:indeterminate:1:4", calls[8], "partial call8")
  assert_same("lease:release", calls[9], "partial call9")
  assert_same("status:failed", calls[10], "partial call10")
end

run_case("all", 4)
run_case("none", 0)
run_case("partial", 2)

print("ok")
EOF
