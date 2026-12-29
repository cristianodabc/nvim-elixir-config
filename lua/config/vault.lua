local M = {}

-- The Obsidian vault folder named by OBSIDIAN_VAULT (escaped spaces and a tilde allowed), or nil when the variable is
-- unset or the folder is missing.
function M.path()
  local env_path = vim.env.OBSIDIAN_VAULT

  if not env_path or env_path == "" then
    return
  end

  local path = vim.fn.expand(env_path:gsub("\\ ", " "):gsub("\\~", "~"))

  if vim.fn.isdirectory(path) == 1 then
    return path
  end
end

-- telescope-project stores one project per line as title=path=workspace=activated=last_accessed and escapes
-- backslash, newline and `=` inside a field with a backslash.
local function escape(value)
  return (value:gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub("=", "\\="))
end

-- The unescaped second field (the path) of a project line.
local function line_path(line)
  local fields = { "" }

  local index = 1
  while index <= #line do
    local char = line:sub(index, index)

    if char == "\\" then
      local escaped = line:sub(index + 1, index + 1)
      local map = { ["\\"] = "\\", n = "\n", ["="] = "=" }
      fields[#fields] = fields[#fields] .. (map[escaped] or char .. escaped)
      index = index + 2
    elseif char == "=" then
      fields[#fields + 1] = ""
      index = index + 1
    else
      fields[#fields] = fields[#fields] .. char
      index = index + 1
    end
  end

  return fields[2]
end

-- Make the vault a project in the picker's list file: append one line when no line has its path, and never rewrite or
-- reorder the others. Does nothing when there is no vault.
function M.ensure_project(projects_file)
  local vault = M.path()

  if not vault then
    return
  end

  vault = vim.fs.normalize(vault)

  local existing = ""
  local handle = io.open(projects_file, "r")

  if handle then
    existing = handle:read("*a")
    handle:close()
  end

  for line in existing:gmatch("[^\n]+") do
    local path = line_path(line)

    if path and vim.fs.normalize(vim.trim(path)) == vault then
      return
    end
  end

  vim.fn.mkdir(vim.fs.dirname(projects_file), "p")

  local file = io.open(projects_file, "a")

  if not file then
    return
  end

  local prefix = (existing ~= "" and existing:sub(-1) ~= "\n") and "\n" or ""

  file:write(
    prefix
      .. table.concat(
        { escape(vim.fs.basename(vault)), escape(vault), "w0", "1", tostring(os.time()) },
        "="
      )
      .. "\n"
  )
  file:close()
end

return M
