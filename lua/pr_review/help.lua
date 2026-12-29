-- The help window: every key of the review tab, grouped, from the key table. `q` or <esc> closes it. The issue screen
-- shows its own key table in the same window.
local keymap = require("pr_review.keymap")

local M = {}

function M.open(_)
  return M.show({
    lines = keymap.help_lines(),
    groups = keymap.GROUPS,
    prefix = keymap.PREFIX,
    title = "PR review: every key",
  })
end

-- Shows `spec.lines` in the help window: the first line, the `groups` and "Mouse" as headings, and the keys of a row
-- that names `prefix` highlighted. `spec.title` is the window's title.
function M.show(spec)
  local lines = spec.lines
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "prreviewhelp"
  local ns = vim.api.nvim_create_namespace("pr_review.help")
  for i, line in ipairs(lines) do
    if i == 1 or vim.tbl_contains(spec.groups, line) or line == "Mouse" then
      vim.api.nvim_buf_set_extmark(
        buf,
        ns,
        i - 1,
        0,
        { end_col = #line, hl_group = "PRReviewSection" }
      )
    elseif line:match("^  %S") and line:find(spec.prefix, 1, true) then
      local stop = line:find(" ", 3, true) or #line
      vim.api.nvim_buf_set_extmark(
        buf,
        ns,
        i - 1,
        2,
        { end_col = stop - 1, hl_group = "PRReviewHintKey" }
      )
    end
  end
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  width = math.min(width + 2, vim.o.columns - 4)
  local height = math.min(#lines, vim.o.lines - 6)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " " .. spec.title .. " ",
    title_pos = "center",
    footer = " q or <esc> closes ",
    footer_pos = "center",
  })
  vim.wo[win].cursorline = true
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  for _, lhs in ipairs({ "q", "<esc>" }) do
    vim.keymap.set(
      "n",
      lhs,
      close,
      { buffer = buf, nowait = true, desc = "PR review: close the help" }
    )
  end
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = close })
  return buf, win
end

return M
