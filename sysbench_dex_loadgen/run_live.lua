#!/usr/bin/env sysbench

local source = debug.getinfo(1, "S").source
local root = source:match("^@(.*/)") or "./"
package.path = table.concat({
  root .. "?.lua",
  root .. "lib/?.lua",
  package.path,
}, ";")

local config = require("config")
local history = require("history")
local live_workload = require("live_workload")
local read_queries = require("read_queries")

sysbench.cmdline.options = config.live_options()

local cfg
local con
local state

function thread_init()
  cfg = config.resolve()
  config.validate(cfg)

  local drv = sysbench.sql.driver()
  con = drv:connect()
  history.assert_live_ready(con)
  state = live_workload.build_state(cfg, sysbench.tid or 0, con, {
    thread_count = tonumber((sysbench.opt or {}).threads) or 1,
  })
end

function event()
  state.event_counter = state.event_counter + 1
  local now_seconds = os.time()
  local path = live_workload.select_statement_path(state, cfg, now_seconds)

  if path == "write" then
    local counts = live_workload.dispatch_write(con, cfg, state)
    live_workload.record_statement_counts(state, counts)
  else
    local read_statements = read_queries.dispatch_read(con, state, cfg) or 0
    live_workload.record_statement_counts(state, {read_statements = read_statements})
  end

  live_workload.maybe_report_statement_mix(state, now_seconds)
end

function thread_done()
  if con then
    con:disconnect()
  end
end
