#!/usr/bin/env sysbench

local source = debug.getinfo(1, "S").source
local root = source:match("^@(.*/)") or "./"
package.path = table.concat({
  root .. "?.lua",
  root .. "lib/?.lua",
  package.path,
}, ";")

local config = require("config")
local catalog = require("catalog")
local db_snapshot = require("db_snapshot")
local derive = require("derive")
local history = require("history")
local materialize = require("materialize")
local prepare_state = require("prepare_state")
local shard_prepare = require("shard_prepare")
local schema = require("schema")
local auxiliary = require("auxiliary")
local validator = require("validate")
local vector_tables = require("vector_tables")

sysbench.cmdline.options = config.prepare_options()

local function phase_flag_present_in_argv()
  local cmdline = sysbench and sysbench.cmdline
  local argv = cmdline and cmdline.argv
  if type(argv) ~= "table" then
    return false
  end

  local index = 0
  while argv[index] ~= nil do
    local arg = tostring(argv[index])
    if arg == "--phase" or arg:match("^%-%-phase=") then
      return true
    end
    index = index + 1
  end

  return false
end

local function run_legacy_prepare(con, cfg)
  local seeded = catalog.seed(con, cfg)
  local price_history_count = history.seed_price_history(con, seeded.pools, cfg)
  local swap_count = history.seed_swaps(con, seeded.pools, cfg)
  local wallet_profile_count = derive.seed_wallet_profiles(con, cfg)
  local pool_stats_count = derive.seed_pool_stats(con)
  local event_count = derive.seed_events(con, cfg)
  local snapshot = db_snapshot.capture(con)
  for key, value in pairs(cfg) do
    snapshot[key] = value
  end
  snapshot.root = root
  local vector_counts = vector_tables.seed(con, snapshot)
  local auxiliary_counts = auxiliary.seed(con, snapshot)
  validator.run(con)

  print(string.format(
    "Catalog seed complete: tokens=%d pools=%d token_safety=%d price_history=%d swaps=%d wallet_profiles=%d pool_stats_live=%d defi_events=%d pattern_embeddings=%d pattern_shape_embeddings=%d pool_snapshots=%d",
    #seeded.tokens,
    #seeded.pools,
    #seeded.token_safety,
    price_history_count,
    swap_count,
    wallet_profile_count,
    pool_stats_count,
    event_count,
    vector_counts.pattern_embeddings or 0,
    vector_counts.pattern_shape_embeddings or 0,
    auxiliary_counts.pool_snapshots or 0
  ))
end

local function run_bootstrap_only(con, cfg)
  local seeded = catalog.seed(con, cfg)
  local vector_counts = vector_tables.seed_static(con, seeded)
  print(string.format(
    "Bootstrap complete: tokens=%d pools=%d token_safety=%d pattern_embeddings=%d",
    #seeded.tokens,
    #seeded.pools,
    #seeded.token_safety,
    vector_counts.pattern_embeddings or 0
  ))
end

local function table_has_rows(con, table_name)
  local sql = string.format("SELECT 1 FROM %s LIMIT 1", tostring(table_name))
  return con:query_row(sql) ~= nil
end

local function tune_materialize_session(con)
  local statements = {
    "SET SESSION tidb_mem_quota_query = 17179869184",
  }

  for _, sql in ipairs(statements) do
    local ok, err = pcall(function()
      con:query(sql)
    end)
    if not ok then
      io.stderr:write(string.format(
        "WARN: failed to apply materialize session tuning '%s': %s\n",
        sql,
        tostring(err)
      ))
    end
  end
end

local function run_shard_prepare(con, cfg)
  assert((tonumber(con:query_row("SELECT COUNT(*) FROM pools")) or 0) > 0, "pools table is empty; run bootstrap first")
  assert((tonumber(con:query_row("SELECT COUNT(*) FROM tokens")) or 0) > 0, "tokens table is empty; run bootstrap first")

  local counts = shard_prepare.run(con, cfg, {
    history = history,
    prepare_state = prepare_state,
    reconnect = function(active_con)
      pcall(function()
        if active_con and active_con.disconnect then
          active_con:disconnect()
        end
      end)

      local drv = sysbench.sql.driver()
      return drv:connect()
    end,
    mark_failed = function(failed_cfg)
      local ok, retry_con = pcall(function()
        local drv = sysbench.sql.driver()
        return drv:connect()
      end)
      if ok and retry_con then
        prepare_state.mark_shard(retry_con, failed_cfg, "failed")
      end
    end,
  })

  print(string.format(
    "Shard prepare complete: run_id=%s shard=%d/%d pools=%d price_history=%d swaps=%d",
    cfg.run_id,
    cfg.shard_id,
    cfg.shard_count,
    counts.pool_count,
    counts.price_history_count,
    counts.swap_count
  ))
end

local function run_materialize_phase(con, cfg)
  assert((tonumber(con:query_row("SELECT COUNT(*) FROM pools")) or 0) > 0, "pools table is empty; run bootstrap first")
  assert((tonumber(con:query_row("SELECT COUNT(*) FROM tokens")) or 0) > 0, "tokens table is empty; run bootstrap first")
  assert(table_has_rows(con, "price_history"), "price_history table is empty; run shard-prepare first")
  assert(table_has_rows(con, "swap_transactions"), "swap_transactions table is empty; run shard-prepare first")
  tune_materialize_session(con)
  local existing_run = prepare_state.ensure_materialize_ready(con, cfg)
  cfg.shard_count = existing_run.shard_count

  prepare_state.ensure_run(con, cfg, {
    phase = cfg.phase,
    run_id = cfg.run_id,
    shard_count = cfg.shard_count,
    token_count = cfg.token_count,
    pool_count = cfg.pool_count,
    hot_pool_count = cfg.hot_pool_count,
    warm_pool_count = cfg.warm_pool_count,
  })

  local counts = materialize.run(con, cfg, {
    prepare_state = prepare_state,
    reconnect = function(active_con)
      pcall(function()
        if active_con and active_con.disconnect then
          active_con:disconnect()
        end
      end)

      local drv = sysbench.sql.driver()
      return drv:connect()
    end,
  })
  print(string.format(
    "Materialize complete: run_id=%s wallet_profiles=%d pool_stats_live=%d defi_events=%d pattern_shape_embeddings=%d pool_snapshots=%d",
    cfg.run_id ~= "" and cfg.run_id or string.format("%s-materialize", cfg.profile),
    counts.wallet_profiles or 0,
    counts.pool_stats_live or 0,
    counts.defi_events or 0,
    counts.pattern_shape_embeddings or 0,
    counts.pool_snapshots or 0
  ))
end

local function cmd_run()
  local cfg = config.resolve()
  config.validate(cfg)
  if cfg.dry_run then
    config.print_summary(cfg)
    return
  end

  local drv = sysbench.sql.driver()
  local con = drv:connect()

  schema.create_all(con, root, cfg)
  if cfg.schema_only then
    return
  end

  if cfg.phase == "shard-prepare" then
    run_shard_prepare(con, cfg)
    return
  end

  if cfg.phase == "materialize" then
    run_materialize_phase(con, cfg)
    return
  end

  if cfg.phase == "bootstrap" and (cfg.phase_explicit or phase_flag_present_in_argv()) then
    run_bootstrap_only(con, cfg)
    return
  end

  run_legacy_prepare(con, cfg)
end

sysbench.cmdline.commands = {
  run = {cmd_run},
}
