local random = require("random")

local M = {}

local function stable_hash(text)
  local hash = 0
  for index = 1, #text do
    hash = (hash * 131 + text:byte(index)) % 2147483647
  end
  return hash
end

local function clamp(value, min_value, max_value)
  if value < min_value then
    return min_value
  end
  if value > max_value then
    return max_value
  end
  return value
end

function M.organic_count_split(total, bias, salt, seed)
  local total_count = math.max(0, math.floor(tonumber(total) or 0))
  local normalized_bias = clamp(tonumber(bias) or 0.5, 0.02, 0.98)

  if total_count == 0 then
    return 0, 0
  end

  local expected = total_count * normalized_bias
  local base = clamp(math.floor(expected + 0.5), 0, total_count)
  if total_count == 1 then
    return base, total_count - base
  end

  local rng_seed = stable_hash(string.format("%s:%s", tostring(salt or ""), tostring(seed or 0)))
  local rng = random.new(math.max(rng_seed, 1))
  local span = math.max(1, math.min(math.floor(math.sqrt(total_count) * 0.75), math.max(1, math.floor(total_count * 0.20))))
  local max_down = math.min(span, base)
  local max_up = math.min(span, total_count - base)
  local direction

  if max_down == 0 and max_up == 0 then
    return base, total_count - base
  elseif max_down == 0 then
    direction = 1
  elseif max_up == 0 then
    direction = -1
  else
    direction = rng:uniform() < 0.5 and -1 or 1
  end

  local magnitude_limit = direction < 0 and max_down or max_up
  local magnitude = math.max(1, magnitude_limit > 0 and rng:integer(1, magnitude_limit) or 1)
  local buys = clamp(base + (direction * magnitude), 0, total_count)
  local legacy = clamp(math.floor(total_count * normalized_bias), 0, total_count)

  if buys == legacy then
    if buys < total_count then
      buys = buys + 1
    elseif buys > 0 then
      buys = buys - 1
    end
  end

  return buys, total_count - buys
end

return M
