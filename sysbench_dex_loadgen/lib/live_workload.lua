local derive = require("derive")
local history = require("history")

local M = {}

local function resolve_thread_count(explicit_thread_count)
  if explicit_thread_count ~= nil then
    return math.max(1, tonumber(explicit_thread_count) or 1)
  end

  if sysbench and sysbench.opt and sysbench.opt.threads then
    return math.max(1, tonumber(sysbench.opt.threads) or 1)
  end

  return 1
end

local function scheduled_due(now_seconds, last_seconds, interval_seconds)
  local normalized_last = tonumber(last_seconds) or 0
  if normalized_last <= 0 then
    return true
  end
  return (now_seconds - normalized_last) >= math.max(1, tonumber(interval_seconds) or 1)
end

local function resolve_shard_interval(interval_seconds, shard_interval_seconds)
  local fallback = math.max(1, tonumber(interval_seconds) or 1)
  return math.max(1, tonumber(shard_interval_seconds) or fallback)
end

local function resolve_shard_count(interval_seconds, shard_interval_seconds)
  local cycle_interval = math.max(1, tonumber(interval_seconds) or 1)
  local shard_interval = resolve_shard_interval(cycle_interval, shard_interval_seconds)
  return math.max(1, math.ceil(cycle_interval / shard_interval))
end

local function next_shard_index(state, cursor_field, shard_count)
  shard_count = math.max(1, tonumber(shard_count) or 1)
  return (math.max(0, tonumber(state[cursor_field]) or 0)) % shard_count
end

local function advance_shard_cursor(state, cursor_field, shard_count)
  shard_count = math.max(1, tonumber(shard_count) or 1)
  state[cursor_field] = (next_shard_index(state, cursor_field, shard_count) + 1) % shard_count
end

local function pick_live_event_batch_count(state, cfg)
  local min_value = math.max(1, tonumber(cfg.live_event_batch_min) or 1)
  local max_value = math.max(min_value, tonumber(cfg.live_event_batch_max) or min_value)

  if state.rng and type(state.rng.integer) == "function" then
    return state.rng:integer(min_value, max_value)
  end

  return math.floor((min_value + max_value) / 2)
end

local function count_swap_rows(con, deps)
  if deps and type(deps.get_swap_row_count) == "function" then
    return tonumber(deps.get_swap_row_count(con)) or 0
  end

  if con and type(con.query_row) == "function" then
    local estimated = tonumber(con:query_row([[
      SELECT COALESCE(table_rows, 0)
      FROM information_schema.tables
      WHERE table_schema = DATABASE()
        AND table_name = 'swap_transactions'
    ]])) or 0
    if estimated > 0 then
      return estimated
    end
  end

  if con and type(con.query_row) == "function" then
    return tonumber(con:query_row("SELECT COUNT(*) FROM swap_transactions")) or 0
  end

  return 0
end

local function emit_due_swaps(con, cfg, state, history_mod, now_seconds)
  local thread_count = math.max(1, tonumber(state.thread_count) or 1)
  local rate_per_thread = (tonumber(cfg.live_swap_inserts_per_sec) or 0) / thread_count
  local elapsed = math.max(0, now_seconds - (tonumber(state.last_swap_emit_at) or now_seconds))
  local pending = (tonumber(state.swap_fractional_carry) or 0) + (elapsed * rate_per_thread)
  local due_rows = math.floor(pending)

  state.swap_fractional_carry = pending - due_rows
  state.last_swap_emit_at = now_seconds

  if due_rows <= 0 then
    return 0, 0
  end

  local emitted = 0
  local statements = 0
  while due_rows > 0 do
    local batch_size = math.min(due_rows, math.max(1, tonumber(cfg.live_batch_size) or 1))
    state.swap_batch_size = batch_size
    emitted = emitted + (history_mod.append_recent_swaps(con, cfg, state) or batch_size)
    statements = statements + 1
    due_rows = due_rows - batch_size
  end

  return emitted, statements
end

local function swaps_due(cfg, state, now_seconds)
  local thread_count = math.max(1, tonumber(state.thread_count) or 1)
  local rate_per_thread = (tonumber(cfg.live_swap_inserts_per_sec) or 0) / thread_count
  local elapsed = math.max(0, now_seconds - (tonumber(state.last_swap_emit_at) or now_seconds))
  local pending = (tonumber(state.swap_fractional_carry) or 0) + (elapsed * rate_per_thread)
  return math.floor(pending) > 0
end

local function write_due(state, cfg, now_seconds)
  if swaps_due(cfg, state, now_seconds) then
    return true
  end

  if not state.is_coordinator then
    return false
  end

  return scheduled_due(now_seconds, state.last_candle_refresh_at, cfg.live_candle_refresh_interval_sec)
    or scheduled_due(now_seconds, state.last_pool_stats_refresh_at, cfg.live_pool_stats_refresh_interval_sec)
    or scheduled_due(now_seconds, state.last_event_refresh_at, cfg.live_event_refresh_interval_sec)
    or scheduled_due(now_seconds, state.last_retention_check_at, cfg.live_swap_retention_check_interval_sec)
end

function M.select_statement_path(state, cfg, now_seconds)
  local write_ratio = math.max(0, math.min(100, tonumber(cfg.write_ratio) or 70))
  local read_ratio = math.max(0, 100 - write_ratio)
  local write_statements = math.max(0, tonumber(state.write_statements) or 0)
  local read_statements = math.max(0, tonumber(state.read_statements) or 0)

  if write_ratio <= 0 then
    return "read"
  end

  if read_ratio <= 0 then
    return "write"
  end

  if write_statements <= 0 then
    if now_seconds ~= nil and not write_due(state, cfg, tonumber(now_seconds) or os.time()) then
      return "read"
    end
    return "write"
  end

  local allowed_reads = (write_statements * read_ratio) / write_ratio
  if read_statements < allowed_reads then
    return "read"
  end

  if now_seconds ~= nil and not write_due(state, cfg, tonumber(now_seconds) or os.time()) then
    return "read"
  end

  return "write"
end

function M.record_statement_counts(state, counts)
  counts = counts or {}
  state.write_statements = math.max(0, tonumber(state.write_statements) or 0) + math.max(0, tonumber(counts.write_statements) or 0)
  state.read_statements = math.max(0, tonumber(state.read_statements) or 0) + math.max(0, tonumber(counts.read_statements) or 0)
end

function M.build_state(cfg, thread_id, con, opts)
  opts = opts or {}

  local state = history.build_live_state(cfg, thread_id, con)
  local now_seconds = tonumber(opts.now_seconds) or os.time()
  local thread_count = resolve_thread_count(opts.thread_count)

  state.thread_count = thread_count
  state.swap_fractional_carry = 0
  state.write_statements = 0
  state.read_statements = 0
  state.last_statement_report_at = now_seconds
  state.last_swap_emit_at = now_seconds - 1
  state.last_candle_refresh_at = now_seconds
  state.last_candle_shard_at = now_seconds
  state.last_pool_stats_refresh_at = now_seconds
  state.last_pool_stats_shard_at = now_seconds
  state.last_event_refresh_at = now_seconds
  state.last_retention_check_at = now_seconds
  state.candle_shard_cursor = 0
  state.pool_stats_shard_cursor = 0

  return state
end

function M.dispatch_write(con, cfg, state, deps)
  deps = deps or {}

  local history_mod = deps.history or history
  local derive_mod = deps.derive or derive
  local now_seconds = tonumber(deps.now_seconds) or os.time()
  local counts = {
    swap_rows = 0,
    candle_rows = 0,
    pool_stats_rows = 0,
    event_rows = 0,
    pruned_rows = 0,
    write_statements = 0,
  }

  counts.swap_rows, counts.write_statements = emit_due_swaps(con, cfg, state, history_mod, now_seconds)

  if not state.is_coordinator then
    return counts
  end

  local candle_shard_interval = resolve_shard_interval(
    cfg.live_candle_refresh_interval_sec,
    cfg.live_candle_shard_interval_sec
  )
  if scheduled_due(
    now_seconds,
    state.last_candle_shard_at or state.last_candle_refresh_at,
    candle_shard_interval
  ) then
    local candle_shard_count = resolve_shard_count(
      cfg.live_candle_refresh_interval_sec,
      cfg.live_candle_shard_interval_sec
    )
    local candle_shard_index = next_shard_index(state, "candle_shard_cursor", candle_shard_count)
    if history_mod.append_recent_candles_shard then
      counts.candle_rows = history_mod.append_recent_candles_shard(
        con,
        cfg,
        state,
        cfg.live_candle_active_pool_count,
        candle_shard_count,
        candle_shard_index
      ) or 0
    else
      counts.candle_rows = history_mod.append_recent_candles(
        con,
        cfg,
        state,
        cfg.live_candle_active_pool_count
      ) or 0
    end
    if counts.candle_rows > 0 then
      counts.write_statements = counts.write_statements + 2
    end
    advance_shard_cursor(state, "candle_shard_cursor", candle_shard_count)
    state.last_candle_shard_at = now_seconds
    state.last_candle_refresh_at = now_seconds
  end

  local pool_stats_shard_interval = resolve_shard_interval(
    cfg.live_pool_stats_refresh_interval_sec,
    cfg.live_pool_stats_shard_interval_sec
  )
  if scheduled_due(
    now_seconds,
    state.last_pool_stats_shard_at or state.last_pool_stats_refresh_at,
    pool_stats_shard_interval
  ) then
    local pool_stats_shard_count = resolve_shard_count(
      cfg.live_pool_stats_refresh_interval_sec,
      cfg.live_pool_stats_shard_interval_sec
    )
    local pool_stats_shard_index = next_shard_index(state, "pool_stats_shard_cursor", pool_stats_shard_count)
    if derive_mod.upsert_live_pool_stats_shard then
      counts.pool_stats_rows = derive_mod.upsert_live_pool_stats_shard(
        con,
        pool_stats_shard_index,
        pool_stats_shard_count
      ) or 0
    else
      counts.pool_stats_rows = derive_mod.upsert_live_pool_stats(con, cfg, state) or 0
    end
    counts.write_statements = counts.write_statements + 1
    advance_shard_cursor(state, "pool_stats_shard_cursor", pool_stats_shard_count)
    state.last_pool_stats_shard_at = now_seconds
    state.last_pool_stats_refresh_at = now_seconds
  end

  if scheduled_due(now_seconds, state.last_event_refresh_at, cfg.live_event_refresh_interval_sec) then
    local event_count = pick_live_event_batch_count(state, cfg)
    counts.event_rows = derive_mod.append_live_events(con, cfg, state, event_count) or 0
    if event_count > 0 then
      counts.write_statements = counts.write_statements + 1
    end
    state.last_event_refresh_at = now_seconds
  end

  if scheduled_due(now_seconds, state.last_retention_check_at, cfg.live_swap_retention_check_interval_sec) then
    local row_count = count_swap_rows(con, deps)
    local excess_count = row_count - (tonumber(cfg.live_swap_retention) or 0) - (tonumber(cfg.live_swap_retention_slack) or 0)
    if excess_count > 0 then
      local delete_batch_size = math.min(
        excess_count,
        math.max(1, tonumber(cfg.live_swap_retention_delete_batch_size) or 50000)
      )
      counts.pruned_rows = derive_mod.prune_swap_retention(con, cfg, delete_batch_size) or 0
      counts.write_statements = counts.write_statements + 1
    end
    state.last_retention_check_at = now_seconds
  end

  return counts
end

function M.maybe_report_statement_mix(state, now_seconds)
  if not state.is_coordinator then
    return
  end

  now_seconds = tonumber(now_seconds) or os.time()
  if (now_seconds - (tonumber(state.last_statement_report_at) or 0)) < 30 then
    return
  end

  local write_statements = math.max(0, tonumber(state.write_statements) or 0)
  local read_statements = math.max(0, tonumber(state.read_statements) or 0)
  local total = write_statements + read_statements
  local write_ratio = total > 0 and ((write_statements * 100.0) / total) or 0.0

  print(string.format(
    "LIVE_STATEMENT_MIX thread=%d write=%d read=%d write_ratio=%.2f",
    tonumber(state.thread_id) or 0,
    write_statements,
    read_statements,
    write_ratio
  ))

  state.last_statement_report_at = now_seconds
end

return M
