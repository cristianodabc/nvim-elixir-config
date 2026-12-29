-- Places review threads on the rows of the unified diff and draws them as virtual lines under their code line. A line
-- with a pending comment of the viewer's gets a "● pending  [e]dit [D]elete" mark, and a folded thread shows only its
-- first line.
local M = {}

-- Per file index: rows by new line number and by old line number.
local function line_index(layout)
  local index = {}
  for row, info in pairs(layout.rows) do
    if info.kind == "code" then
      local entry = index[info.file]
      if not entry then
        entry = { new = {}, old = {} }
        index[info.file] = entry
      end
      local line = info.line
      if line.new and line.kind ~= "del" then
        entry.new[line.new] = row
      end
      if line.old and line.kind ~= "add" then
        entry.old[line.old] = row
      end
    end
  end
  return index
end

-- Returns `placed` ({ [row] = { thread index, ... } }) and sets `thread.row` (1-based) and `thread.file` on each
-- thread. A thread whose line is no longer in the diff (outdated) goes under its file header with `thread.detached`.
-- A thread on a file that is not in the PR any more gets no row.
function M.place(pr, layout)
  local file_by_path = {}
  for i, file in ipairs(pr.files) do
    file_by_path[file.path] = i
  end
  local index = line_index(layout)
  local placed = {}
  for t, thread in ipairs(pr.threads) do
    thread.row, thread.detached = nil, nil
    local f = file_by_path[thread.path]
    thread.file = f
    if f then
      local rows = index[f] or { new = {}, old = {} }
      local row
      if not thread.outdated and thread.line then
        row = (thread.side == "LEFT" and rows.old or rows.new)[thread.line]
      end
      if not row then
        row = layout.sections[f].header
        thread.detached = true
      end
      thread.row = row
      placed[row] = placed[row] or {}
      table.insert(placed[row], t)
    end
  end
  return placed
end

local function wrap(text, width)
  local out = {}
  for _, para in ipairs(vim.split(text, "\n", { plain = true })) do
    para = para:gsub("\r$", "")
    if para == "" then
      out[#out + 1] = ""
    else
      while vim.fn.strdisplaywidth(para) > width do
        local cut = width
        local space = para:sub(1, width):match(".*()%s")
        if space and space > width / 2 then
          cut = space
        end
        out[#out + 1] = para:sub(1, cut)
        para = para:sub(cut + 1)
      end
      out[#out + 1] = para
    end
  end
  return out
end

M.PENDING_MARK = "● pending  [e]dit [D]elete"

-- Virtual lines for one thread, indented by `indent` columns and wrapped at `width`. A folded thread is one line.
function M.virt_lines(thread, indent, width, folded)
  local pad = string.rep(" ", indent)
  local dim = thread.resolved
  local body_hl = dim and "PRReviewThreadDim" or "PRReviewThreadBody"
  local bar = { "▎ ", dim and "PRReviewThreadDim" or "PRReviewThreadBar" }
  local lines = {}
  local status = {}
  if thread.resolved then
    status[#status + 1] = "resolved"
  end
  if thread.detached then
    status[#status + 1] = ("outdated, line %s"):format(thread.line or thread.original_line or "?")
  end
  if folded then
    local first = thread.comments[1] or { author = "?" }
    local n = #thread.comments
    local text = ("▸ %s · %d comment%s, folded"):format(first.author, n, n == 1 and "" or "s")
    if #status > 0 then
      text = text .. " · " .. table.concat(status, ", ")
    end
    return { { { pad, "" }, bar, { text, "PRReviewThreadDim" } }, { { "", "" } } }
  end
  for i, comment in ipairs(thread.comments) do
    local head = {
      { pad, "" },
      bar,
      { comment.author, dim and "PRReviewThreadDim" or "PRReviewThreadAuthor" },
    }
    if comment.pending then
      head[#head + 1] = { "  pending", "PRReviewPending" }
    end
    if i == 1 and #status > 0 then
      head[#head + 1] = { "  " .. table.concat(status, ", "), "PRReviewThreadDim" }
    end
    lines[#lines + 1] = head
    for _, text in ipairs(wrap(comment.text or comment.body, math.max(width - indent - 2, 20))) do
      lines[#lines + 1] = { { pad, "" }, bar, { text, body_hl } }
    end
  end
  lines[#lines + 1] = { { "", "" } }
  return lines
end

local function viewer_pending(thread)
  for _, comment in ipairs(thread.comments) do
    if comment.pending and comment.mine then
      return true
    end
  end
  return false
end

-- Draws every placed thread in `buf` under its row; `folded` is a set of folded thread ids. Returns the spans of the
-- virtual lines, so a click can find its thread: { [row] = { { thread = t, first = offset, count = n }, ... } }.
function M.apply(buf, ns, pr, placed, indent, width, folded)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local spans = {}
  for row, list in pairs(placed) do
    local virt, pending = {}, false
    spans[row] = {}
    for _, t in ipairs(list) do
      local thread = pr.threads[t]
      local lines = M.virt_lines(thread, indent, width, folded and folded[thread.id])
      table.insert(spans[row], { thread = t, first = #virt, count = #lines })
      vim.list_extend(virt, lines)
      pending = pending or viewer_pending(thread)
    end
    local opts = { virt_lines = virt }
    if pending then
      opts.virt_text = { { M.PENDING_MARK, "PRReviewPendingMark" } }
      opts.virt_text_pos = "eol"
    end
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, opts)
  end
  return spans
end

-- The threads on a row, as thread tables.
function M.at_row(pr, placed, row)
  local out = {}
  for _, t in ipairs(placed[row] or {}) do
    out[#out + 1] = pr.threads[t]
  end
  return out
end

return M
