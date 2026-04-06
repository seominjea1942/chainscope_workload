local M = {}

local MS_THRESHOLD = 100000000000

local function parse_number(value)
  if value == nil then
    return nil
  end

  if type(value) == "number" then
    return value
  end

  return tonumber(tostring(value))
end

function M.normalize_epoch_ms(value)
  local numeric = parse_number(value)
  if numeric == nil then
    return nil
  end

  numeric = math.floor(numeric)
  if math.abs(numeric) >= MS_THRESHOLD then
    return numeric
  end

  return numeric * 1000
end

function M.epoch_ms_to_seconds(value)
  local epoch_ms = M.normalize_epoch_ms(value)
  if epoch_ms == nil then
    return nil
  end

  return math.floor(epoch_ms / 1000)
end

function M.epoch_ms_to_datetime(value)
  local seconds = M.epoch_ms_to_seconds(value)
  if seconds == nil then
    return value
  end

  return os.date("!%Y-%m-%d %H:%M:%S", seconds)
end

function M.seconds_to_ms(value)
  local numeric = parse_number(value)
  if numeric == nil then
    return nil
  end

  return math.floor(numeric * 1000)
end

function M.sql_unix_ms(expr)
  return string.format("CAST(UNIX_TIMESTAMP(%s) * 1000 AS SIGNED)", expr)
end

return M
