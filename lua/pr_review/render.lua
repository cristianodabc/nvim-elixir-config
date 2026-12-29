-- Lays out the main buffer: every changed file as a section with a header line, a separator before each hunk that says
-- how many unchanged lines it hides, and the hunk's lines. Buffer text holds only the code; line numbers and the +/-
-- mark are inline virtual text, so yanking and searching see the code alone. `build` is pure; `apply` draws it.
local counts = require("pr_review.counts")
local diff = require("pr_review.diff")

local M = {}

M.NOTES = {
  binary = "Binary file not shown.",
  renamed = "File renamed without changes.",
  omitted = "GitHub omits this diff because it is too large. Press gx to open it in the browser.",
}

function M.header_text(file)
  local path = file.path
  if file.old_path and file.old_path ~= file.path then
    path = file.old_path .. " → " .. file.path
  end
  return ("%s  %s  +%d -%d"):format(file.status, path, file.additions, file.deletions)
end

function M.separator_text(hidden, hunk)
  local text = hidden > 0 and ("⋯ %d hidden line%s"):format(hidden, hidden == 1 and "" or "s")
    or "⋯"
  if hunk.context and hunk.context ~= "" then
    text = text .. "  " .. hunk.context
  end
  return text
end

-- Returns the layout: `lines` (buffer text), `rows` (per 1-based row: kind, file index, hunk index, diff line),
-- `sections` (per file: header row, last row and each hunk separator row) and `width` (digits of the largest line number).
-- `pr` needs only `files`, so a commit's files lay out the same way; `empty` is the line shown when there are none.
function M.build(pr, empty)
  local lines, rows, sections = {}, {}, {}
  local largest = 1
  local function add(text, row)
    lines[#lines + 1] = text
    rows[#lines] = row
    return #lines
  end
  for i, file in ipairs(pr.files) do
    if i > 1 then
      add("", { kind = "blank", file = i - 1 })
    end
    local section = { header = add(M.header_text(file), { kind = "header", file = i }), hunks = {} }
    if file.note then
      add(M.NOTES[file.note], { kind = "note", file = i })
    end
    for h, hunk in ipairs(file.hunks) do
      local hidden = diff.hidden_before(file.hunks, h)
      section.hunks[h] =
        add(M.separator_text(hidden, hunk), { kind = "hunk", file = i, hunk = h, hidden = hidden })
      for _, line in ipairs(hunk.lines) do
        add(line.text, { kind = "code", file = i, hunk = h, line = line })
        largest = math.max(largest, line.old or 0, line.new or 0)
      end
    end
    section.last = #lines
    sections[i] = section
  end
  if #lines == 0 then
    add(empty or "This pull request has no changed files.", { kind = "note" })
  end
  return {
    lines = lines,
    rows = rows,
    sections = sections,
    width = #tostring(largest),
    files = pr.files,
  }
end

local SIGN = { add = "+", del = "-", ctx = " " }

-- The gutter shown before a code line: old number, new number and the +/- mark.
function M.gutter(layout, line)
  local fmt = "%" .. layout.width .. "s"
  return (fmt .. " " .. fmt .. " %s "):format(line.old or "", line.new or "", SIGN[line.kind])
end

-- Width of the gutter, so virtual lines and notes can line up with the code.
function M.gutter_width(layout)
  return layout.width * 2 + 4
end

local LINE_HL = { add = "PRReviewAdd", del = "PRReviewDelete" }
local SIGN_HL = { add = "PRReviewAddSign", del = "PRReviewDeleteSign", ctx = "PRReviewGutter" }

-- Draws the layout into `buf`: text, gutters, line backgrounds, headers and separators.
function M.apply(buf, ns, layout)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, layout.lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local pad = string.rep(" ", M.gutter_width(layout))
  for row, info in pairs(layout.rows) do
    local r = row - 1
    if info.kind == "code" then
      local line = info.line
      vim.api.nvim_buf_set_extmark(buf, ns, r, 0, {
        virt_text = { { M.gutter(layout, line), SIGN_HL[line.kind] } },
        virt_text_pos = "inline",
        line_hl_group = LINE_HL[line.kind],
        right_gravity = false,
      })
    elseif info.kind == "header" then
      vim.api.nvim_buf_set_extmark(buf, ns, r, 0, {
        end_row = r,
        end_col = #layout.lines[row],
        hl_group = "PRReviewHeader",
        line_hl_group = "PRReviewHeaderLine",
      })
      local file = layout.files and layout.files[info.file]
      if file then
        -- the header ends with `+N -M`: color each half as the panel does
        local plus = "+" .. file.additions
        local minus = "-" .. file.deletions
        local text = layout.lines[row]
        local minus_at = #text - #minus
        local plus_at = minus_at - 1 - #plus
        for _, part in ipairs({
          { plus_at, plus_at + #plus, file.additions > 0 and counts.ADD_HL or counts.ZERO_HL },
          { minus_at, #text, file.deletions > 0 and counts.DEL_HL or counts.ZERO_HL },
        }) do
          vim.api.nvim_buf_set_extmark(buf, ns, r, part[1], {
            end_row = r,
            end_col = part[2],
            hl_group = part[3],
            priority = 4200,
          })
        end
      end
    elseif info.kind == "hunk" then
      vim.api.nvim_buf_set_extmark(buf, ns, r, 0, {
        virt_text = { { pad, "PRReviewHunk" } },
        virt_text_pos = "inline",
        end_row = r,
        end_col = #layout.lines[row],
        hl_group = "PRReviewHunk",
        line_hl_group = "PRReviewHunkLine",
        right_gravity = false,
      })
    elseif info.kind == "note" then
      vim.api.nvim_buf_set_extmark(buf, ns, r, 0, {
        virt_text = { { pad, "PRReviewNote" } },
        virt_text_pos = "inline",
        end_row = r,
        end_col = #layout.lines[row],
        hl_group = "PRReviewNote",
        right_gravity = false,
      })
    end
  end
end

-- The section (file index) a row belongs to, or nil.
function M.file_at(layout, row)
  local info = layout.rows[row]
  return info and info.file
end

return M
