-- The left panel: the review status line (pending comments and how to submit, clickable), title, author, state and
-- checks, the changed files grouped by folder with status letters and viewed
-- marks, then the review threads and the viewer's pending comments by file and line. `build` is pure; `apply` draws.
local counts = require("pr_review.counts")
local header = require("pr_review.header")
local icons = require("pr_review.icons")
local model = require("pr_review.model")

local M = {}

M.WIDTH = 42

local STATUS_HL = {
  A = "PRReviewAddSign",
  D = "PRReviewDeleteSign",
  M = "PRReviewModified",
  R = "PRReviewModified",
}

local function wrap(text, width)
  local out, line = {}, ""
  for word in text:gmatch("%S+") do
    if line == "" then
      line = word
    elseif vim.fn.strdisplaywidth(line .. " " .. word) <= width then
      line = line .. " " .. word
    else
      out[#out + 1] = line
      line = word
    end
  end
  if line ~= "" or #out == 0 then
    out[#out + 1] = line
  end
  return out
end

local function first_line(text)
  local line = vim.trim(((text or ""):match("^[^\n]*") or ""):gsub("%*%*", ""))
  return line
end

local function thread_label(pr, thread)
  local first = thread.comments[1] or { author = "?", text = "" }
  local where = ("%s:%s"):format(
    pr.files[thread.file] and pr.files[thread.file].base or thread.path,
    thread.line or "-"
  )
  return ("%s %s %s"):format(where, first.author, first_line(first.text or first.body))
end

-- The review status line: how many pending comments the viewer has and the key that submits them, or how to start.
function M.status_text(pr)
  local pending = 0
  for _, thread in ipairs(pr.threads) do
    for _, comment in ipairs(thread.comments) do
      if comment.pending and comment.mine then
        pending = pending + 1
      end
    end
  end
  if pending > 0 then
    return (" Review: %d pending comment%s  [S] Submit"):format(pending, pending == 1 and "" or "s")
  end
  if pr.pending_review then
    return " Review: started, no comments  [S] Submit"
  end
  return " Review: none yet  [c] comment to begin"
end

-- Returns { lines, items, marks }: `items[row]` is { kind = "status" }, { kind = "file", file = i } or
-- { kind = "thread", thread = t }; `marks` are { row, start_col, end_col, group } (1-based rows).
function M.build(pr, viewed, width)
  width = width or M.WIDTH
  local lines, items, marks = {}, {}, {}
  local function add(text, item, group)
    lines[#lines + 1] = text
    items[#lines] = item
    if group then
      marks[#marks + 1] = { #lines, 0, #text, group }
    end
    return #lines
  end
  local status = add(M.status_text(pr), { kind = "status" }, "PRReviewStatus")
  local key = lines[status]:find("%[%a%]")
  if key then
    marks[#marks + 1] = { status, key - 1, #lines[status], "PRReviewHintKey" }
  end
  add("")
  for _, line in ipairs(wrap(pr.title, width - 2)) do
    add(" " .. line, nil, "PRReviewTitle")
  end
  local pill = header.pill(pr.state)
  local state_row =
    add((" %s  #%d by %s"):format(pill.text, pr.number, pr.author), nil, "PRReviewMeta")
  marks[#marks + 1] = { state_row, 1, 1 + #pill.text, pill.hl, 4200 }
  local summary = counts.summary(pr)
  local summary_row = add(" " .. summary.text, nil, "PRReviewMeta")
  vim.list_extend(marks, counts.marks(summary_row, 1 + summary.stat_col, summary.stat))
  local checks = pr.checks
  add(
    " " .. model.checks_text(checks),
    nil,
    checks.failed > 0 and "PRReviewFail"
      or checks.pending > 0 and "PRReviewWait"
      or checks.total > 0 and "PRReviewOk"
      or "PRReviewMeta"
  )
  if pr.base_ref and pr.head_ref then
    local row = add((" %s ← %s"):format(pr.base_ref, pr.head_ref), nil, "PRReviewMeta")
    marks[#marks + 1] = { row, 1, 1 + #pr.base_ref, "PRReviewBranch", 4200 }
    marks[#marks + 1] = { row, #lines[row] - #pr.head_ref, #lines[row], "PRReviewBranch", 4200 }
  end
  local facts = header.facts(pr, width)
  local base = #lines
  for _, line in ipairs(facts.lines) do
    add(line)
  end
  for _, mark in ipairs(facts.marks) do
    marks[#marks + 1] = { mark[1] + base, mark[2], mark[3], mark[4], 4200 }
  end
  add("")
  local seen = 0
  for _, file in ipairs(pr.files) do
    if viewed[file.path] then
      seen = seen + 1
    end
  end
  add((" Files  %d/%d viewed"):format(seen, #pr.files), nil, "PRReviewSection")
  for _, group in ipairs(pr.groups) do
    if group.dir ~= "" then
      local folder = {}
      for _, i in ipairs(group.files) do
        folder[#folder + 1] = pr.files[i]
      end
      local stat = counts.stat(counts.sum(folder))
      local text, stat_col = counts.align("  " .. group.dir .. "/", stat, width)
      local row = add(text)
      marks[#marks + 1] = { row, 0, stat_col, "PRReviewFolder" }
      vim.list_extend(marks, counts.marks(row, stat_col, stat))
    end
    local indent = group.dir ~= "" and "    " or "  "
    for _, i in ipairs(group.files) do
      local file = pr.files[i]
      local check = viewed[file.path] and "[x]" or "[ ]"
      local mark = icons.get("file_" .. file.status)
      if mark == "" then
        mark = file.status
      end
      local stat = counts.stat(file.additions, file.deletions)
      local text, stat_col =
        counts.align(("%s%s %s %s"):format(indent, check, mark, file.base), stat, width)
      local row = add(text, { kind = "file", file = i })
      vim.list_extend(marks, counts.marks(row, stat_col, stat))
      local status_col = #indent + #check + 1
      marks[#marks + 1] =
        { row, #indent, #indent + #check, viewed[file.path] and "PRReviewViewed" or "PRReviewMeta" }
      marks[#marks + 1] =
        { row, status_col, status_col + #mark, STATUS_HL[file.status] or "PRReviewModified" }
    end
  end
  local open, pending = {}, {}
  for t, thread in ipairs(pr.threads) do
    if thread.any_pending then
      pending[#pending + 1] = t
    end
    if not thread.pending then
      open[#open + 1] = t
    end
  end
  add("")
  add(
    (" Threads  %d"):format(#open) .. (pr.threads_truncated and " (first 100)" or ""),
    nil,
    "PRReviewSection"
  )
  if #open == 0 then
    add("  No review threads.", nil, "PRReviewMeta")
  end
  for _, t in ipairs(open) do
    local thread = pr.threads[t]
    add(
      "  " .. thread_label(pr, thread),
      { kind = "thread", thread = t },
      thread.resolved and "PRReviewThreadDim" or nil
    )
  end
  add("")
  add((" Pending  %d"):format(#pending), nil, "PRReviewSection")
  if #pending == 0 then
    add("  No pending comments.", nil, "PRReviewMeta")
  end
  for _, t in ipairs(pending) do
    add("  " .. thread_label(pr, pr.threads[t]), { kind = "thread", thread = t }, "PRReviewPending")
  end
  return { lines = lines, items = items, marks = marks }
end

-- The panel row of a file, so the panel can follow the cursor in the main buffer.
function M.row_of_file(built, file)
  for row, item in pairs(built.items) do
    if item.kind == "file" and item.file == file then
      return row
    end
  end
end

-- Draws a built `{ lines, marks }` into `buf`; the page views of the review tab draw through it too. A mark is
-- { row, start_col, end_col, group, priority, line_hl }: the last two are optional, and with `line_hl` the group paints
-- the whole row.
function M.apply(buf, ns, built)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, built.lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(built.marks) do
    local opts = { end_row = mark[1] - 1, end_col = mark[3], priority = mark[5] }
    opts[mark[6] and "line_hl_group" or "hl_group"] = mark[4]
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, mark[1] - 1, mark[2], opts)
  end
end

return M
