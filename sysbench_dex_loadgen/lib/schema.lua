local M = {}

local function trim(value)
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function read_file(path)
  local handle, err = io.open(path, "r")
  if not handle then
    error(err)
  end

  local contents = handle:read("*a")
  handle:close()
  return contents
end

local function split_statements(sql)
  local statements = {}

  for chunk in sql:gmatch("(.-);") do
    local statement = trim(chunk)
    if statement ~= "" then
      statements[#statements + 1] = statement
    end
  end

  return statements
end

local function render_portable(sql)
  local lines = {}

  for line in (sql .. "\n"):gmatch("(.-)\n") do
    if not line:find("VECTOR INDEX", 1, true) then
      line = line:gsub("`embedding` vector%(%d+%)", "`embedding` JSON")
      line = line:gsub(" WITH PARSER STANDARD", "")
      line = line:gsub("AUTO_RANDOM%(%d+%)", "AUTO_INCREMENT")
      lines[#lines + 1] = line
    end
  end

  sql = table.concat(lines, "\n")
  sql = sql:gsub(",\n%);", "\n);")
  return sql
end

local function detect_live_vector_support(con)
  local ok, version = pcall(function()
    return tostring(con:query_row("SELECT VERSION()") or "")
  end)

  if not ok then
    return false
  end

  local major, minor = version:match("TiDB%-v(%d+)%.(%d+)")
  major = tonumber(major)
  minor = tonumber(minor)

  if not major or not minor then
    return false
  end

  if not (major > 8 or (major == 8 and minor >= 4)) then
    return false
  end

  local tiflash_count_ok, tiflash_count = pcall(function()
    return tonumber(
      con:query_row("SELECT COUNT(*) FROM information_schema.CLUSTER_INFO WHERE LOWER(TYPE) LIKE 'tiflash%%'")
    ) or 0
  end)

  if not tiflash_count_ok then
    return false
  end

  return tiflash_count > 0
end

local function resolved_sql(con, root, cfg)
  local sql = read_file(root .. "schema.sql")
  local schema_mode = (cfg and cfg.schema_mode) or "auto"

  if schema_mode == "live" then
    return sql
  end

  if schema_mode == "portable" then
    return render_portable(sql)
  end

  return detect_live_vector_support(con) and sql or render_portable(sql)
end

function M.create_all(con, root, cfg)
  local sql = resolved_sql(con, root, cfg)
  local statements = split_statements(sql)

  for _, statement in ipairs(statements) do
    con:query(statement)
  end
end

return M
