-- Line counts as GitHub writes them: `+1,204 -87`, and the summary `32 files  +1,204 -87`. Pure text helpers; the
-- panel, the tab strip and the folder rows draw them, green for additions and red for deletions.
local M = {}

M.ADD_HL = "PRReviewAddSign"
M.DEL_HL = "PRReviewDeleteSign"
M.ZERO_HL = "PRReviewMeta"

-- 1204 -> "1,204"
function M.number(n)
  local text = tostring(math.floor(n or 0))
  local out = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (out:gsub("^,", ""))
end

-- { additions, deletions } summed over a list of files.
function M.sum(files)
  local adds, dels = 0, 0
  for _, file in ipairs(files or {}) do
    adds = adds + (file.additions or 0)
    dels = dels + (file.deletions or 0)
  end
  return adds, dels
end

-- The pull request's totals: GitHub's own additions and deletions fields, or the sum over its files when it gave none.
function M.total(pr)
  if pr.additions and pr.deletions then
    return pr.additions, pr.deletions
  end
  return M.sum(pr.files)
end

-- `+N -M`, and where each half sits: the `+N` part spans bytes [0, plus_end) and the `-M` part [minus_start, #text).
-- All ASCII, so a byte is a column.
function M.stat(adds, dels)
  local plus = "+" .. M.number(adds)
  local minus = "-" .. M.number(dels)
  return {
    text = plus .. " " .. minus,
    plus_end = #plus,
    minus_start = #plus + 1,
    adds = adds,
    dels = dels,
  }
end

-- Marks for a stat whose text starts at byte `col` of `row`: a zero count stays quiet instead of green or red.
function M.marks(row, col, stat)
  return {
    { row, col, col + stat.plus_end, stat.adds > 0 and M.ADD_HL or M.ZERO_HL, 4200 },
    {
      row,
      col + stat.minus_start,
      col + #stat.text,
      stat.dels > 0 and M.DEL_HL or M.ZERO_HL,
      4200,
    },
  }
end

-- `32 files  +1,204 -87` as { text, stat_col, stat } for a pull request.
function M.summary(pr)
  local adds, dels = M.total(pr)
  local files = pr.changed_files or #pr.files
  local head = ("%s file%s  "):format(M.number(files), files == 1 and "" or "s")
  return { text = head .. M.stat(adds, dels).text, stat_col = #head, stat = M.stat(adds, dels) }
end

-- GitHub's sentence over the file list: `Showing 32 changed files with 1,204 additions and 87 deletions.` as
-- { text, marks } where the marks are { start_col, end_col, group } over the numbers with their words.
function M.sentence(pr)
  local adds, dels = M.total(pr)
  local files = pr.changed_files or #pr.files
  local function plural(n, word)
    return ("%s %s%s"):format(M.number(n), word, n == 1 and "" or "s")
  end
  local head = "Showing " .. plural(files, "changed file") .. " with "
  local plus = plural(adds, "addition")
  local mid = " and "
  local minus = plural(dels, "deletion")
  return {
    text = head .. plus .. mid .. minus .. ".",
    marks = {
      { #head, #head + #plus, adds > 0 and M.ADD_HL or M.ZERO_HL },
      { #head + #plus + #mid, #head + #plus + #mid + #minus, dels > 0 and M.DEL_HL or M.ZERO_HL },
    },
  }
end

-- `left` and the stat as one line of `width` display columns: the stat on the right, `left` cut with an ellipsis when
-- the two do not fit. Returns the text and the byte column where the stat starts.
function M.align(left, stat, width)
  local room = width - vim.fn.strdisplaywidth(stat.text) - 2
  if vim.fn.strdisplaywidth(left) > room then
    local whole, keep = left, vim.fn.strchars(left)
    repeat
      keep = keep - 1
      left = vim.fn.strcharpart(whole, 0, keep) .. "…"
    until keep <= 1 or vim.fn.strdisplaywidth(left) <= room
  end
  local gap = width - 1 - vim.fn.strdisplaywidth(left) - #stat.text
  local text = left .. string.rep(" ", math.max(gap, 1)) .. stat.text
  return text, #text - #stat.text
end

return M
