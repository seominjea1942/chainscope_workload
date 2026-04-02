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
local schema = require("schema")
local auxiliary = require("auxiliary")
local validator = require("validate")
local vector_tables = require("vector_tables")

sysbench.cmdline.options = config.prepare_options()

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

sysbench.cmdline.commands = {
  run = {cmd_run},
}
