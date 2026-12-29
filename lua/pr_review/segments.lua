-- A line made of segments { text, group }: the views build rows this way so a color never needs a byte count by hand.
local M = {}

-- The line's text and its marks as { from, to, group } in bytes (0-based, `to` exclusive).
function M.join(segments)
  local text, marks = "", {}
  for _, seg in ipairs(segments) do
    if seg[2] and seg[1] ~= "" then
      marks[#marks + 1] = { #text, #text + #seg[1], seg[2] }
    end
    text = text .. seg[1]
  end
  return text, marks
end

-- Appends the line to `lines` and its marks to `marks` as { row, from, to, group }; returns the row.
function M.push(lines, marks, segments)
  local text, row_marks = M.join(segments)
  lines[#lines + 1] = text
  for _, mark in ipairs(row_marks) do
    marks[#marks + 1] = { #lines, mark[1], mark[2], mark[3] }
  end
  return #lines
end

return M
