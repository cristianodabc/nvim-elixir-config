-- Issue and pull request references in a line of text, as GitHub links them: `#12`, `owner/name#12`, and an issue or
-- pull request URL. A Conversation row and the issue page find what `<cr>` opens here. Pure.
local M = {}

local NAME = "[%w_.%-]+"

-- Every reference in `line`, left to right: { from, to, owner, name, number } with 1-based inclusive byte columns.
-- `repo` ({ owner, name }) is the repository a bare `#12` belongs to; with no `repo` a bare one is skipped.
function M.all(line, repo)
  local out = {}
  local function free(from, to)
    for _, ref in ipairs(out) do
      if from <= ref.to and to >= ref.from then
        return false
      end
    end
    return true
  end
  local function add(from, to, owner, name, number)
    if free(from, to) then
      out[#out + 1] =
        { from = from, to = to, owner = owner, name = name, number = tonumber(number) }
    end
  end
  for from, owner, name, kind, number, stop in
    line:gmatch("()https?://[%w.%-]+/(" .. NAME .. ")/(" .. NAME .. ")/(%a+)/(%d+)()")
  do
    if kind == "issues" or kind == "pull" then
      add(from, stop - 1, owner, name, number)
    end
  end
  for from, owner, name, number, stop in line:gmatch("()(" .. NAME .. ")/(" .. NAME .. ")#(%d+)()") do
    add(from, stop - 1, owner, name, number)
  end
  if repo then
    for from, number, stop in line:gmatch("()#(%d+)()") do
      local before = from > 1 and line:sub(from - 1, from - 1) or ""
      if not before:match("[%w_/&]") then
        add(from, stop - 1, repo.owner, repo.name, number)
      end
    end
  end
  table.sort(out, function(a, b)
    return a.from < b.from
  end)
  return out
end

-- The reference under the 0-based byte column `col` (as the cursor gives it), or nil. With `only`, a line that holds
-- exactly one reference gives that one wherever the cursor is.
function M.at(line, col, repo, only)
  local refs = M.all(line or "", repo)
  for _, ref in ipairs(refs) do
    if col + 1 >= ref.from and col + 1 <= ref.to then
      return ref
    end
  end
  if only and #refs == 1 then
    return refs[1]
  end
  return nil
end

-- `owner/name#12`.
function M.text(ref)
  return ("%s/%s#%d"):format(ref.owner, ref.name, ref.number)
end

return M
