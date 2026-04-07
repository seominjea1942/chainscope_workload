local json = require("json")

local M = {}

local function read_file(path)
  local handle, err = io.open(path, "r")
  if not handle then
    error(err)
  end

  local contents = handle:read("*a")
  handle:close()
  return contents
end

local function decode_file(path)
  return json.decode(read_file(path))
end

local function sanitize_string(value)
  value = value:gsub("\237[\160-\191][\128-\191]", "")
  value = value:gsub("%z", "")
  return value
end

local function sanitize_value(value)
  if type(value) == "string" then
    return sanitize_string(value)
  end

  if type(value) ~= "table" then
    return value
  end

  for key, child in pairs(value) do
    value[key] = sanitize_value(child)
  end

  return value
end

local function ensure_table(value, label)
  if type(value) ~= "table" then
    error(label .. " must be a JSON object or array")
  end
end

local function require_fields(row, fields, label)
  for _, field in ipairs(fields) do
    if row[field] == nil then
      error(label .. " missing field: " .. field)
    end
  end
end

local function validate_manifest(manifest)
  ensure_table(manifest, "catalog manifest")
  require_fields(
    manifest,
    {
      "schema_version",
      "counts",
      "digests",
      "seed_tokens",
      "warnings",
    },
    "catalog manifest"
  )

  if manifest.schema_version ~= "solana-dex-catalog.v1" then
    error("unsupported catalog schema_version: " .. tostring(manifest.schema_version))
  end

  ensure_table(manifest.counts, "catalog manifest counts")
  require_fields(manifest.counts, {"tokens", "pools"}, "catalog manifest counts")
end

local function validate_tokens(tokens)
  ensure_table(tokens, "catalog tokens")
  local token_by_address = {}
  for index, token in ipairs(tokens) do
    ensure_table(token, string.format("catalog token #%d", index))
    require_fields(
      token,
      {
        "address",
        "symbol",
        "name",
        "snapshot_at",
      },
      string.format("catalog token #%d", index)
    )
    token_by_address[token.address] = token
  end

  return token_by_address
end

local function validate_pools(pools, token_by_address)
  ensure_table(pools, "catalog pools")
  for index, pool in ipairs(pools) do
    ensure_table(pool, string.format("catalog pool #%d", index))
    require_fields(
      pool,
      {
        "address",
        "token_base_address",
        "token_quote_address",
        "price_usd",
        "liquidity_usd",
        "snapshot_at",
      },
      string.format("catalog pool #%d", index)
    )
    if not token_by_address[pool.token_base_address] then
      error("catalog pool references missing token: " .. tostring(pool.address))
    end
    if not token_by_address[pool.token_quote_address] then
      error("catalog pool references missing token: " .. tostring(pool.address))
    end
  end
end

function M.read_manifest(path)
  local manifest = sanitize_value(decode_file(path .. "/manifest.json"))
  validate_manifest(manifest)
  return manifest
end

function M.load(path)
  local manifest = M.read_manifest(path)
  local tokens = sanitize_value(decode_file(path .. "/catalog_tokens.json"))
  local pools = sanitize_value(decode_file(path .. "/catalog_pools.json"))
  local token_by_address = validate_tokens(tokens)
  validate_pools(pools, token_by_address)

  if manifest.counts.tokens ~= #tokens then
    error(
      string.format(
        "catalog manifest token count mismatch: manifest=%s actual=%d",
        tostring(manifest.counts.tokens),
        #tokens
      )
    )
  end
  if manifest.counts.pools ~= #pools then
    error(
      string.format(
        "catalog manifest pool count mismatch: manifest=%s actual=%d",
        tostring(manifest.counts.pools),
        #pools
      )
    )
  end

  return {
    manifest = manifest,
    tokens = tokens,
    pools = pools,
  }
end

return M
