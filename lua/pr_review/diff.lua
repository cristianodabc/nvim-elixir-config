-- Parses a unified diff patch, as GitHub returns it per file, into hunks of lines with old and new line numbers.
local M = {}

local function count(text)
  if text == "" then
    return 1
  end
  return tonumber(text)
end

-- Returns a list of hunks: { old_start, old_count, new_start, new_count, context, lines }, where each line is
-- { kind = "ctx" | "add" | "del", old = n | nil, new = n | nil, text = string, no_eol = true | nil }.
function M.parse(patch)
  local hunks = {}
  if not patch or patch == "" then
    return hunks
  end
  local hunk, old, new
  for _, raw in ipairs(vim.split(patch, "\n", { plain = true })) do
    local line = raw:gsub("\r$", "")
    local ostart, ocount, nstart, ncount, context =
      line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@ ?(.*)$")
    if ostart then
      hunk = {
        old_start = tonumber(ostart),
        old_count = count(ocount),
        new_start = tonumber(nstart),
        new_count = count(ncount),
        context = context,
        lines = {},
      }
      hunks[#hunks + 1] = hunk
      old, new = hunk.old_start, hunk.new_start
    elseif hunk then
      local mark, text = line:sub(1, 1), line:sub(2)
      if mark == "+" then
        hunk.lines[#hunk.lines + 1] = { kind = "add", new = new, text = text }
        new = new + 1
      elseif mark == "-" then
        hunk.lines[#hunk.lines + 1] = { kind = "del", old = old, text = text }
        old = old + 1
      elseif mark == "\\" then
        local last = hunk.lines[#hunk.lines]
        if last then
          last.no_eol = true
        end
      else
        hunk.lines[#hunk.lines + 1] = { kind = "ctx", old = old, new = new, text = text }
        old, new = old + 1, new + 1
      end
    end
  end
  return hunks
end

-- The last line a hunk covers on one side, or the line before it when the side is empty.
local function last_line(start, n)
  if n == 0 then
    return start
  end
  return start + n - 1
end

-- How many unchanged lines sit between the previous hunk (or the file start) and this one. A side with no lines
-- (an added or deleted file) carries no position, so the other side is used.
function M.hidden_before(hunks, i)
  local hunk, prev = hunks[i], hunks[i - 1]
  local use_new = hunk.new_count > 0 or hunk.old_count == 0
  local start = use_new and hunk.new_start or hunk.old_start
  if not prev then
    return math.max(start - 1, 0)
  end
  local prev_end = use_new and last_line(prev.new_start, prev.new_count)
    or last_line(prev.old_start, prev.old_count)
  return math.max(start - prev_end - 1, 0)
end

return M
