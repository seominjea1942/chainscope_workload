local random = require("random")
local reference = require("reference")

local M = {}

local BASE58_ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
local SYMBOL_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"

local function stable_hash_with_params(text, multiplier, modulus)
  local hash = 0
  for index = 1, #text do
    hash = (hash * multiplier + text:byte(index)) % modulus
  end
  return hash
end

local function stable_hash(text)
  return stable_hash_with_params(text, 131, 2147483647)
end

local function base58_address(namespace, index, salt)
  local key
  if salt == nil or salt == "" then
    key = string.format("%s:%s", namespace, tostring(index))
  else
    key = string.format("%s:%s:%s", namespace, tostring(index), tostring(salt))
  end

  local seed = stable_hash(key)
  local rng = random.new(math.max(seed, 1))
  local length = 32 + ((seed + (tonumber(index) or 0) * 7) % 13)
  local chars = {}

  for position = 1, length do
    local alphabet_index = rng:integer(1, #BASE58_ALPHABET)
    chars[position] = BASE58_ALPHABET:sub(alphabet_index, alphabet_index)
  end

  return table.concat(chars)
end

function M.token_address(index)
  return base58_address("token", index)
end

function M.pool_address(index)
  return base58_address("pool", index)
end

function M.wallet_address(index, salt)
  return base58_address("wallet", index, salt)
end

function M.transaction_signature(namespace, salt)
  local key = string.format("tx:%s:%s", tostring(namespace or "tx"), tostring(salt or ""))
  local chars = {}
  local hash_specs = {
    {multiplier = 131, modulus = 2147483647},
    {multiplier = 137, modulus = 2147483629},
    {multiplier = 149, modulus = 2147483587},
    {multiplier = 163, modulus = 2147483563},
  }

  for _, spec in ipairs(hash_specs) do
    local seed = stable_hash_with_params(key, spec.multiplier, spec.modulus)
    local rng = random.new(math.max(seed, 1))
    for _ = 1, 22 do
      local alphabet_index = rng:integer(1, #BASE58_ALPHABET)
      chars[#chars + 1] = BASE58_ALPHABET:sub(alphabet_index, alphabet_index)
    end
  end

  return table.concat(chars)
end

function M.token_profile(index)
  local identities = reference.synthetic_token_identities
  local ordinal = math.max(1, tonumber(index) or 1)
  local identity = identities[((ordinal - 1) % #identities) + 1]
  local cycle = math.floor((ordinal - 1) / #identities)
  local symbol = identity.symbol

  if cycle > 0 then
    local cycle_index = (cycle * #identities) + ordinal
    local suffix = {}
    local value = cycle_index
    for position = 3, 1, -1 do
      local alphabet_index = (value % #SYMBOL_ALPHABET) + 1
      suffix[position] = SYMBOL_ALPHABET:sub(alphabet_index, alphabet_index)
      value = math.floor(value / #SYMBOL_ALPHABET)
    end
    local prefix = string.upper(identity.symbol:sub(1, math.min(2, #identity.symbol)))
    symbol = prefix .. table.concat(suffix)
    if symbol == identity.symbol then
      symbol = prefix .. "ZZY"
    end
  end

  return {
    name = identity.name,
    symbol = symbol,
    category = identity.category,
  }
end

return M
