local json = require("json")
local sql_util = require("sql_util")

local M = {}

local sql_quote = sql_util.quote

local function sql_integer(value)
  return string.format("%.0f", tonumber(value) or 0)
end
local immutable_run_keys = {
  "profile",
  "shard_count",
  "token_count",
  "pool_count",
  "hot_pool_count",
  "warm_pool_count",
  "swap_count",
  "wallet_count",
  "event_count",
  "history_hours",
  "candle_interval_min",
  "seed",
}

local function run_id(cfg)
  if cfg.run_id and cfg.run_id ~= "" then
    return cfg.run_id
  end
  return string.format("%s-%s", cfg.profile or "run", cfg.phase or "bootstrap")
end

local function each_result_row(result, callback)
  if not result then
    return
  end

  if result.nrows ~= nil then
    for _ = 1, tonumber(result.nrows) or 0 do
      local row = result:fetch_row()
      if not row then
        break
      end
      callback(row)
    end
    return
  end

  while true do
    local row = result:fetch_row()
    if not row then
      break
    end
    callback(row)
  end
end

local function query_single_row(con, sql)
  local result = con:query(sql)
  if not result then
    return nil
  end

  if result.nrows ~= nil and (tonumber(result.nrows) or 0) <= 0 then
    return nil
  end

  return result:fetch_row()
end

local function row_count(con, sql)
  return tonumber(con:query_row(sql)) or 0
end

local function build_run_config(cfg, manifest)
  local payload = {
    run_id = run_id(cfg),
    profile = cfg.profile or "tiny",
    shard_count = tonumber(cfg.shard_count) or 1,
    token_count = tonumber(cfg.token_count) or 0,
    pool_count = tonumber(cfg.pool_count) or 0,
    hot_pool_count = tonumber(cfg.hot_pool_count) or 0,
    warm_pool_count = tonumber(cfg.warm_pool_count) or 0,
    swap_count = tonumber(cfg.swap_count) or 0,
    wallet_count = tonumber(cfg.wallet_count) or 0,
    event_count = tonumber(cfg.event_count) or 0,
    history_hours = tonumber(cfg.history_hours) or 0,
    candle_interval_min = tonumber(cfg.candle_interval_min) or 0,
    seed = tonumber(cfg.seed) or 0,
    resume_from = tostring(cfg.resume_from or ""),
  }

  for key, value in pairs(manifest or {}) do
    payload[key] = value
  end

  return payload
end

local function decode_append_batch(row)
  if not row then
    return nil
  end

  return {
    batch_start_seq = tonumber(row[1]) or 0,
    batch_end_seq = tonumber(row[2]) or 0,
    start_rng_state = tonumber(row[3]) or 0,
    next_rng_state = tonumber(row[4]) or 0,
    status = tostring(row[5] or ""),
    owner_id = tostring(row[6] or ""),
    lease_token = tostring(row[7] or ""),
    attempt = tonumber(row[8]) or 0,
    commit_mode = tostring(row[9] or ""),
    last_error = row[10],
  }
end

local function load_append_lease_row(con, cfg)
  return query_single_row(con, string.format(
    "SELECT run_id, shard_id, owner_id, lease_token, lease_expires_at, heartbeat_at " ..
      "FROM prepare_append_shard_leases WHERE run_id = %s AND shard_id = %d LIMIT 1",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0
  ))
end

local function ensure_append_lease_owner(con, cfg, lease)
  local row = load_append_lease_row(con, cfg)
  assert(row, string.format(
    "append shard lease missing for run-id=%s shard=%d",
    tostring(run_id(cfg)),
    tonumber(cfg.shard_id) or 0
  ))

  local owner_id = tostring(row[3] or "")
  local lease_token = tostring(row[4] or "")
  assert(
    owner_id == tostring((lease or {}).owner_id) and lease_token == tostring((lease or {}).lease_token),
    string.format(
      "append shard lease lost for run-id=%s shard=%d",
      tostring(run_id(cfg)),
      tonumber(cfg.shard_id) or 0
    )
  )

  return {
    run_id = tostring(row[1] or ""),
    shard_id = tonumber(row[2]) or 0,
    owner_id = owner_id,
    lease_token = lease_token,
    lease_expires_at = row[5],
    heartbeat_at = row[6],
  }
end

local function assert_run_config_compatible(existing, payload)
  local differing = {}
  local existing_config = existing and existing.config or {}

  for _, key in ipairs(immutable_run_keys) do
    local existing_value = existing_config[key]
    local current_value = payload[key]
    if existing_value ~= nil and current_value ~= nil and existing_value ~= current_value then
      differing[#differing + 1] = key
    end
  end

  assert(
    #differing == 0,
    string.format(
      "prepare run config mismatch for run-id=%s: %s",
      tostring(existing.run_id),
      table.concat(differing, ", ")
    )
  )
end

function M.ensure_run(con, cfg, manifest)
  local payload = build_run_config(cfg, manifest)
  local existing = M.load_run(con, cfg)
  if existing then
    assert_run_config_compatible(existing, payload)
  end

  con:query(string.format(
    "REPLACE INTO prepare_runs (run_id, phase, profile, shard_count, config_json) VALUES (%s, %s, %s, %d, %s)",
    sql_quote(run_id(cfg)),
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(cfg.profile or "tiny"),
    tonumber(cfg.shard_count) or 1,
    sql_quote(json.encode(payload))
  ))
end

function M.mark_shard(con, cfg, status)
  con:query(string.format(
    "REPLACE INTO prepare_shard_progress (run_id, shard_id, phase, status) VALUES (%s, %d, %s, %s)",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(status or "pending")
  ))
end

function M.load_shard_checkpoint(con, cfg, stage)
  local checkpoint_where = string.format(
    "run_id = %s AND shard_id = %d AND phase = %s AND stage = %s",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(stage or "swaps")
  )
  if row_count(con, "SELECT COUNT(*) FROM prepare_shard_checkpoints WHERE " .. checkpoint_where) == 0 then
    return nil
  end

  local row = query_single_row(con, string.format(
    "SELECT stage, next_swap_index, rng_state FROM prepare_shard_checkpoints " ..
      "WHERE %s LIMIT 1",
    checkpoint_where
  ))
  if not row then
    return nil
  end

  return {
    stage = row[1],
    next_swap_index = tonumber(row[2]) or 1,
    rng_state = tonumber(row[3]) or 0,
  }
end

function M.save_shard_checkpoint(con, cfg, stage, next_swap_index, rng_state)
  con:query(string.format(
    "REPLACE INTO prepare_shard_checkpoints " ..
      "(run_id, shard_id, phase, stage, next_swap_index, rng_state) VALUES (%s, %d, %s, %s, %s, %s)",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(cfg.phase or "bootstrap"),
    sql_quote(stage or "swaps"),
    sql_integer(next_swap_index),
    sql_integer(rng_state)
  ))
end

function M.acquire_append_shard_lease(con, cfg, options)
  local owner_id = tostring((options or {}).owner_id or "")
  local lease_token = tostring((options or {}).lease_token or "")
  local lease_ttl_sec = math.max(30, tonumber((options or {}).lease_ttl_sec) or 300)

  assert(owner_id ~= "", "append shard lease owner_id is required")
  assert(lease_token ~= "", "append shard lease lease_token is required")

  con:query(string.format(
    "INSERT INTO prepare_append_shard_leases " ..
      "(run_id, shard_id, owner_id, lease_token, lease_expires_at, heartbeat_at) " ..
      "VALUES (%s, %d, %s, %s, DATE_ADD(CURRENT_TIMESTAMP, INTERVAL %d SECOND), CURRENT_TIMESTAMP) " ..
      "ON DUPLICATE KEY UPDATE " ..
      "owner_id = IF(lease_expires_at <= CURRENT_TIMESTAMP OR owner_id = %s, %s, owner_id), " ..
      "lease_token = IF(lease_expires_at <= CURRENT_TIMESTAMP OR owner_id = %s, %s, lease_token), " ..
      "lease_expires_at = IF(lease_expires_at <= CURRENT_TIMESTAMP OR owner_id = %s, " ..
      "DATE_ADD(CURRENT_TIMESTAMP, INTERVAL %d SECOND), lease_expires_at), " ..
      "heartbeat_at = IF(lease_expires_at <= CURRENT_TIMESTAMP OR owner_id = %s, CURRENT_TIMESTAMP, heartbeat_at)",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(owner_id),
    sql_quote(lease_token),
    lease_ttl_sec,
    sql_quote(owner_id),
    sql_quote(owner_id),
    sql_quote(owner_id),
    sql_quote(lease_token),
    sql_quote(owner_id),
    lease_ttl_sec,
    sql_quote(owner_id)
  ))

  return ensure_append_lease_owner(con, cfg, {
    owner_id = owner_id,
    lease_token = lease_token,
  })
end

function M.renew_append_shard_lease(con, cfg, lease, options)
  local lease_ttl_sec = math.max(30, tonumber((options or {}).lease_ttl_sec) or 300)
  local current = ensure_append_lease_owner(con, cfg, lease)

  con:query(string.format(
    "UPDATE prepare_append_shard_leases SET " ..
      "lease_expires_at = DATE_ADD(CURRENT_TIMESTAMP, INTERVAL %d SECOND), " ..
      "heartbeat_at = CURRENT_TIMESTAMP " ..
      "WHERE run_id = %s AND shard_id = %d AND owner_id = %s AND lease_token = %s",
    lease_ttl_sec,
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(current.owner_id),
    sql_quote(current.lease_token)
  ))

  return ensure_append_lease_owner(con, cfg, current)
end

function M.release_append_shard_lease(con, cfg, lease)
  if not lease then
    return
  end

  con:query(string.format(
    "DELETE FROM prepare_append_shard_leases " ..
      "WHERE run_id = %s AND shard_id = %d AND owner_id = %s AND lease_token = %s",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_quote(tostring(lease.owner_id or "")),
    sql_quote(tostring(lease.lease_token or ""))
  ))
end

function M.load_inflight_append_swap_batch(con, cfg)
  return decode_append_batch(query_single_row(con, string.format(
    "SELECT batch_start_seq, batch_end_seq, start_rng_state, COALESCE(next_rng_state, 0), " ..
      "status, COALESCE(owner_id, ''), COALESCE(lease_token, ''), attempt, " ..
      "COALESCE(commit_mode, ''), last_error " ..
      "FROM prepare_append_swap_batches " ..
      "WHERE run_id = %s AND shard_id = %d AND status = 'claimed' " ..
      "ORDER BY batch_start_seq ASC LIMIT 1",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0
  )))
end

function M.claim_next_append_swap_batch(con, cfg, lease, target_swaps, batch_size, initial_rng_state)
  local active_lease = ensure_append_lease_owner(con, cfg, lease)
  local last_row = query_single_row(con, string.format(
    "SELECT batch_end_seq, COALESCE(next_rng_state, 0) FROM prepare_append_swap_batches " ..
      "WHERE run_id = %s AND shard_id = %d AND status = 'committed' " ..
      "ORDER BY batch_start_seq DESC LIMIT 1",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0
  ))

  local batch_start_seq = 1
  local start_rng_state = tonumber(initial_rng_state) or 0
  if last_row then
    batch_start_seq = (tonumber(last_row[1]) or 0) + 1
    start_rng_state = tonumber(last_row[2]) or 0
  end

  if batch_start_seq > (tonumber(target_swaps) or 0) then
    return nil
  end

  local resolved_batch_size = math.max(1, tonumber(batch_size) or 1)
  local batch_end_seq = math.min(tonumber(target_swaps) or 0, batch_start_seq + resolved_batch_size - 1)

  con:query(string.format(
    "INSERT INTO prepare_append_swap_batches " ..
      "(run_id, shard_id, batch_start_seq, batch_end_seq, start_rng_state, status, owner_id, lease_token, attempt) " ..
      "VALUES (%s, %d, %s, %s, %s, 'claimed', %s, %s, 1)",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_integer(batch_start_seq),
    sql_integer(batch_end_seq),
    sql_integer(start_rng_state),
    sql_quote(active_lease.owner_id),
    sql_quote(active_lease.lease_token)
  ))

  return {
    batch_start_seq = batch_start_seq,
    batch_end_seq = batch_end_seq,
    start_rng_state = start_rng_state,
    next_rng_state = 0,
    status = "claimed",
    owner_id = active_lease.owner_id,
    lease_token = active_lease.lease_token,
    attempt = 1,
    commit_mode = "",
    last_error = nil,
  }
end

function M.shrink_append_swap_batch(con, cfg, lease, batch, new_end_seq, last_error)
  local active_lease = ensure_append_lease_owner(con, cfg, lease)
  local current = decode_append_batch(query_single_row(con, string.format(
    "SELECT batch_start_seq, batch_end_seq, start_rng_state, COALESCE(next_rng_state, 0), " ..
      "status, COALESCE(owner_id, ''), COALESCE(lease_token, ''), attempt, " ..
      "COALESCE(commit_mode, ''), last_error " ..
      "FROM prepare_append_swap_batches " ..
      "WHERE run_id = %s AND shard_id = %d AND batch_start_seq = %s LIMIT 1",
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_integer((batch or {}).batch_start_seq)
  )))

  assert(current, string.format(
    "append swap batch missing for run-id=%s shard=%d start=%s",
    tostring(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    tostring((batch or {}).batch_start_seq)
  ))
  assert(current.status == "claimed", "append swap batch must remain claimed while shrinking")

  local resolved_end_seq = math.max(current.batch_start_seq, tonumber(new_end_seq) or current.batch_end_seq)
  local next_attempt = math.max(1, current.attempt + 1)

  con:query(string.format(
    "UPDATE prepare_append_swap_batches SET " ..
      "batch_end_seq = %s, owner_id = %s, lease_token = %s, attempt = %d, last_error = %s " ..
      "WHERE run_id = %s AND shard_id = %d AND batch_start_seq = %s AND status = 'claimed'",
    sql_integer(resolved_end_seq),
    sql_quote(active_lease.owner_id),
    sql_quote(active_lease.lease_token),
    next_attempt,
    sql_quote(tostring(last_error or "")),
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_integer(current.batch_start_seq)
  ))

  current.batch_end_seq = resolved_end_seq
  current.owner_id = active_lease.owner_id
  current.lease_token = active_lease.lease_token
  current.attempt = next_attempt
  current.last_error = tostring(last_error or "")
  return current
end

function M.mark_append_swap_batch_committed(con, cfg, lease, batch, commit_mode, next_rng_state)
  local active_lease = ensure_append_lease_owner(con, cfg, lease)

  con:query(string.format(
    "UPDATE prepare_append_swap_batches SET " ..
      "status = 'committed', owner_id = %s, lease_token = %s, commit_mode = %s, " ..
      "next_rng_state = %s, committed_at = CURRENT_TIMESTAMP, last_error = NULL " ..
      "WHERE run_id = %s AND shard_id = %d AND batch_start_seq = %s AND status = 'claimed'",
    sql_quote(active_lease.owner_id),
    sql_quote(active_lease.lease_token),
    sql_quote(tostring(commit_mode or "direct")),
    sql_integer(next_rng_state),
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_integer((batch or {}).batch_start_seq)
  ))
end

function M.mark_append_swap_batch_indeterminate(con, cfg, lease, batch, last_error)
  local active_lease = ensure_append_lease_owner(con, cfg, lease)

  con:query(string.format(
    "UPDATE prepare_append_swap_batches SET " ..
      "status = 'indeterminate', owner_id = %s, lease_token = %s, last_error = %s " ..
      "WHERE run_id = %s AND shard_id = %d AND batch_start_seq = %s AND status = 'claimed'",
    sql_quote(active_lease.owner_id),
    sql_quote(active_lease.lease_token),
    sql_quote(tostring(last_error or "")),
    sql_quote(run_id(cfg)),
    tonumber(cfg.shard_id) or 0,
    sql_integer((batch or {}).batch_start_seq)
  ))
end

function M.load_materialize_checkpoints(con, cfg)
  local checkpoints = {}
  local checkpoint_where = string.format("run_id = %s", sql_quote(run_id(cfg)))
  if row_count(con, "SELECT COUNT(*) FROM prepare_materialize_checkpoints WHERE " .. checkpoint_where) == 0 then
    return checkpoints
  end

  local result = con:query(string.format(
    "SELECT stage, status, updated_at FROM prepare_materialize_checkpoints WHERE %s",
    checkpoint_where
  ))
  if not result then
    return checkpoints
  end

  each_result_row(result, function(row)
    local stage = tostring(row[1] or "")
    if stage ~= "" then
      checkpoints[stage] = {
        stage = stage,
        status = tostring(row[2] or ""),
        updated_at = row[3],
      }
    end
  end)

  return checkpoints
end

function M.save_materialize_checkpoint(con, cfg, stage, status)
  con:query(string.format(
    "REPLACE INTO prepare_materialize_checkpoints (run_id, stage, status) VALUES (%s, %s, %s)",
    sql_quote(run_id(cfg)),
    sql_quote(stage or ""),
    sql_quote(status or "running")
  ))
end

function M.load_run(con, cfg)
  local run_where = string.format("run_id = %s", sql_quote(run_id(cfg)))
  if row_count(con, "SELECT COUNT(*) FROM prepare_runs WHERE " .. run_where) == 0 then
    return nil
  end

  local row = query_single_row(con, string.format(
    "SELECT run_id, phase, profile, shard_count, config_json FROM prepare_runs WHERE %s LIMIT 1",
    run_where
  ))
  if not row then
    return nil
  end

  local decoded = {}
  if row[5] and row[5] ~= "" then
    decoded = json.decode(row[5])
  end

  return {
    run_id = row[1],
    phase = row[2],
    profile = row[3],
    shard_count = tonumber(row[4]) or 0,
    config = decoded,
  }
end

local function expected_swap_rows_for_shard(total_swaps, shard_count, shard_id)
  local expected_shards = math.max(1, tonumber(shard_count) or 0)
  local swaps = math.max(0, tonumber(total_swaps) or 0)
  local shard = math.max(0, tonumber(shard_id) or 0)
  local base = math.floor(swaps / expected_shards)
  local remainder = swaps % expected_shards
  if shard < remainder then
    return base + 1
  end
  return base
end

local function load_committed_append_rows_by_shard(con, run_id_value)
  local rows_by_shard = {}
  local result = con:query(string.format(
    "SELECT shard_id, COALESCE(SUM(batch_end_seq - batch_start_seq + 1), 0) " ..
      "FROM prepare_append_swap_batches " ..
      "WHERE run_id = %s AND status = 'committed' GROUP BY shard_id",
    sql_quote(run_id_value)
  ))

  each_result_row(result, function(row)
    rows_by_shard[tonumber(row[1]) or 0] = tonumber(row[2]) or 0
  end)

  return rows_by_shard
end

local function append_ledger_ready_for_materialize(con, existing)
  local total_swaps = tonumber(((existing or {}).config or {}).swap_count) or 0
  if total_swaps <= 0 then
    return false
  end

  local expected = math.max(1, tonumber((existing or {}).shard_count) or 0)
  local live_leases = row_count(con, string.format(
    "SELECT COUNT(*) FROM prepare_append_shard_leases WHERE run_id = %s",
    sql_quote(existing.run_id)
  ))
  if live_leases ~= 0 then
    return false
  end

  local outstanding_batches = row_count(con, string.format(
    "SELECT COUNT(*) FROM prepare_append_swap_batches " ..
      "WHERE run_id = %s AND status <> 'committed'",
    sql_quote(existing.run_id)
  ))
  if outstanding_batches ~= 0 then
    return false
  end

  local committed_rows_by_shard = load_committed_append_rows_by_shard(con, existing.run_id)
  for shard_id = 0, expected - 1 do
    local expected_rows = expected_swap_rows_for_shard(total_swaps, expected, shard_id)
    local committed_rows = tonumber(committed_rows_by_shard[shard_id]) or 0
    if committed_rows < expected_rows then
      return false
    end
  end

  return true
end

local function reconcile_materialize_ready_shards(con, existing)
  local expected = math.max(1, tonumber((existing or {}).shard_count) or 0)
  for shard_id = 0, expected - 1 do
    M.mark_shard(con, {
      run_id = existing.run_id,
      shard_id = shard_id,
      phase = "shard-prepare",
    }, "completed")
  end
end

function M.ensure_materialize_ready(con, cfg)
  local existing = M.load_run(con, cfg)
  assert(existing, string.format("prepare run not found for run-id=%s; run shard-prepare first", tostring(cfg.run_id)))

  local expected = math.max(1, tonumber(existing.shard_count) or 0)
  local completed = tonumber(con:query_row(string.format(
    "SELECT COUNT(*) FROM prepare_shard_progress WHERE run_id = %s AND phase = 'shard-prepare' AND status = 'completed'",
    sql_quote(existing.run_id)
  ))) or 0

  if completed ~= expected and append_ledger_ready_for_materialize(con, existing) then
    reconcile_materialize_ready_shards(con, existing)
    completed = tonumber(con:query_row(string.format(
      "SELECT COUNT(*) FROM prepare_shard_progress WHERE run_id = %s AND phase = 'shard-prepare' AND status = 'completed'",
      sql_quote(existing.run_id)
    ))) or 0
  end

  assert(
    completed == expected,
    string.format(
      "materialize requires all shard-prepare shards to complete for run-id=%s (completed %d/%d)",
      existing.run_id,
      completed,
      expected
    )
  )

  return existing
end

return M
