#!/usr/bin/env sysbench

local source = debug.getinfo(1, "S").source
local root = source:match("^@(.*/)") or "./"
package.path = table.concat({
  root .. "?.lua",
  root .. "lib/?.lua",
  package.path,
}, ";")

local config = require("config")
local db_snapshot = require("db_snapshot")
local derive = require("derive")
local history = require("history")
local auxiliary = require("auxiliary")
local vector_tables = require("vector_tables")
local read_queries = require("read_queries")

sysbench.cmdline.options = config.live_options()

local cfg
local con
local state

local function refresh_materialized_tables()
  derive.refresh_live_tables(con, cfg)
  local snapshot = db_snapshot.capture(con)
  vector_tables.seed(con, snapshot)
  auxiliary.seed(con, snapshot)
end

function thread_init()
  cfg = config.resolve()
  config.validate(cfg)

  local drv = sysbench.sql.driver()
  con = drv:connect()
  history.assert_live_ready(con)
  state = history.build_live_state(cfg, sysbench.tid or 0, con)
end

function event()
  state.event_counter = state.event_counter + 1
  local roll = state.rng:uniform() * 100

  if roll < cfg.write_ratio then
    -- Write path: swap append, candle update, derive refresh
    history.append_recent_swaps(con, cfg, state)

    -- Candle refresh replaces the current interval rows, so keep it single-writer.
    if state.is_coordinator then
      history.append_recent_candles(con, cfg, state)
    end

    if state.is_coordinator and state.event_counter % state.derive_every == 0 then
      derive.refresh_live_tables(con, cfg)
    end
  else
    -- Read path: pool detail, volume aggregation, or trending query
    read_queries.dispatch_read(con, state, cfg)
  end
end

function thread_done()
  if con then
    if state and state.is_coordinator then
      refresh_materialized_tables()
    end
    con:disconnect()
  end
end
