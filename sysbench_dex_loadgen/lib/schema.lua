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

function M.create_all(con, root)
  local sql = read_file(root .. "schema.sql")
  local statements = split_statements(sql)

  for _, statement in ipairs(statements) do
    con:query(statement)
  end
end

return M
