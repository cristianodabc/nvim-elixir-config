-- Viewed marks per file, kept in one JSON file under Neovim's state directory and keyed by repository, PR number and
-- head SHA, so a new push starts with nothing viewed. Saving a PR's marks drops that PR's marks for older heads.
local M = {}

function M.path()
  return vim.fn.stdpath("state") .. "/pr_review/viewed.json"
end

function M.key(pr)
  return ("%s/%s#%d@%s"):format(pr.owner, pr.name, pr.number, pr.head_sha or "")
end

local function read_all()
  local fd = io.open(M.path(), "r")
  if not fd then
    return {}
  end
  local text = fd:read("*a")
  fd:close()
  local ok, data = pcall(vim.json.decode, text)
  if not ok or type(data) ~= "table" then
    return {}
  end
  return data
end

-- Returns the set of viewed paths for the PR: { [path] = true }.
function M.load(pr)
  local set = {}
  for _, path in ipairs(read_all()[M.key(pr)] or {}) do
    set[path] = true
  end
  return set
end

-- Saves the set of viewed paths. Returns true, or false and a message.
function M.save(pr, set)
  local all = read_all()
  local prefix = ("%s/%s#%d@"):format(pr.owner, pr.name, pr.number)
  for key in pairs(all) do
    if key:sub(1, #prefix) == prefix then
      all[key] = nil
    end
  end
  local paths = vim.tbl_keys(set)
  table.sort(paths)
  if #paths > 0 then
    all[M.key(pr)] = paths
  end
  local file = M.path()
  vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
  local tmp = file .. ".tmp"
  local fd, err = io.open(tmp, "w")
  if not fd then
    return false, err
  end
  fd:write(vim.json.encode(vim.tbl_isempty(all) and vim.empty_dict() or all))
  fd:close()
  local ok, rename_err = os.rename(tmp, file)
  if not ok then
    return false, rename_err
  end
  return true
end

return M
