-- References to Linear issues in text: identifiers such as ABC-123, and issue links.
local M = {}

local URL = "https?://linear%.app/[%w%-_]+/issue/(%w+%-%d+)[%w%-_/#%%]*"

-- The identifier in what the user typed: ABC-123 in any case, or an issue link. Nil for anything else.
function M.parse(text)
  text = vim.trim(text or "")
  local id = text:match("^%a%w*%-%d+$") or text:match("^" .. URL)
  return id and id:upper() or nil
end

-- The identifier under byte column `col` (0-based) of `line`, or nil.
function M.at(line, col)
  for _, pattern in ipairs({ "()" .. URL .. "()", "%f[%w]()(%u%w*%-%d+)()%f[^%w]" }) do
    local init = 1
    while true do
      local from, id, to = line:match(pattern, init)
      if not from then
        break
      end
      if col + 1 >= from and col + 1 < to then
        return id:upper()
      end
      init = to
    end
  end
end

return M
