local M = {}

local ok, bit = pcall(require, "bit")
if not ok then
  bit = require("bit32")
end

local band = bit.band
local bxor = bit.bxor
local bnot = bit.bnot
local rshift = bit.rshift

local crc32_table

local function to_uint32(value)
  if value < 0 then
    return value + 4294967296
  end
  return value
end

local function build_crc32_table()
  local tbl = {}
  for i = 0, 255 do
    local crc = i
    for _ = 1, 8 do
      if band(crc, 1) == 1 then
        crc = bxor(0xEDB88320, rshift(crc, 1))
      else
        crc = rshift(crc, 1)
      end
    end
    tbl[i + 1] = to_uint32(crc)
  end
  return tbl
end

function M.crc32(text)
  local input = tostring(text or "")
  if not crc32_table then
    crc32_table = build_crc32_table()
  end

  local crc = 0xFFFFFFFF
  for i = 1, #input do
    local byte = input:byte(i)
    local index = band(bxor(crc, byte), 0xFF) + 1
    crc = bxor(rshift(crc, 8), crc32_table[index])
  end

  return to_uint32(band(bnot(crc), 0xFFFFFFFF))
end

function M.pool_home_shard(pool_address, shard_count)
  local shards = math.max(1, tonumber(shard_count) or 1)
  return M.crc32(pool_address) % shards
end

function M.owned_by_current_shard(pool_address, cfg)
  local shard_count = math.max(1, tonumber((cfg or {}).shard_count) or 1)
  local shard_id = tonumber((cfg or {}).shard_id) or 0
  return M.pool_home_shard(pool_address, shard_count) == shard_id
end

function M.filter_owned_pools(pools, cfg)
  local filtered = {}
  for _, pool in ipairs(pools or {}) do
    if M.owned_by_current_shard(pool.address, cfg) then
      filtered[#filtered + 1] = pool
    end
  end
  return filtered
end

return M
