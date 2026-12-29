-- Linear: read issues in their own tab page, laid out like Linear and drawn like the pull request reviewer. Read-only:
-- nothing here creates, edits or comments on an issue.
--
-- The key: a personal API key in the environment variable LINEAR_API_KEY, set before nvim starts. It is sent only to
-- Linear and never written anywhere.
--
-- Opening
--   `<leader>ll` or `:Linear`            the issue list; read again each time
--   `<leader>ln`, `:Linear ABC-123`      one issue, by identifier or link
--   `<leader>l/`                         search every issue for words
--   `<leader>lc` or `:Linear cycle`      the issues of the current cycle
--   `<leader>lC` or `:Linear cycles`     a team's cycles
--   `r` or `:LinearRefresh`              fetch the page again; the cursor stays on the same row
--
-- The list (linear.list_view) groups issues under their status, most urgent first, then last updated. It starts on the
-- issues assigned to you; `g1` `g2` `g3` `g4` show yours, a team's, a project's or a search (`g/` too). `s` `ga` `gl`
-- `gp` filter by status, assignee, label and priority, `F` picks a filter and `X` clears them. The view and filters are
-- kept for the next time, except a search. Open issues stop at 500 and closed ones at the last 50 updated, unless the
-- status filter asks for them; the list says when Linear has more.
--
-- A cycle's issues are the same list, with the cycle's dates and progress on top and its closed issues all read; `g5`
-- shows the current one and `g6` (linear.cycle_view) lists a team's cycles, current first, then upcoming, then past,
-- where `<cr>` opens one. With more than one team, both ask which. A cycle is not kept for the next time.
--
-- An issue (linear.issue_view) shows its properties, the description, sub-issues and related issues, then the comments
-- and history in time order. `<cr>` opens the parent, a sub-issue, a related issue or an ABC-123 under the cursor; `q` or
-- `<bs>` goes back the same way. `gx` opens the browser, `gY` copies the link, `a` lists what applies at the cursor and
-- `?` shows every key.
local M = {}

local configured = false

-- The list with "", or one issue as ABC-123 or its link.
function M.open(arg)
  require("linear.screen").open(arg)
end

function M.search()
  require("linear.screen").search()
end

-- Asks for an identifier or link, then opens the issue.
function M.prompt()
  vim.ui.input({ prompt = "Linear issue (ABC-123 or link): " }, function(input)
    if input and vim.trim(input) ~= "" then
      M.open(input)
    end
  end)
end

function M.current_cycle()
  require("linear.screen").current_cycle()
end

function M.cycles()
  require("linear.screen").cycles()
end

function M.refresh()
  require("linear.screen").refresh()
end

-- `opts.status_order` (default "active"): the order of the status headings, see linear.config.
function M.setup(opts)
  require("linear.config").set(opts)
  if configured then
    return
  end
  configured = true
  local marks = require("linear.marks")
  marks.setup()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("LinearHighlights", { clear = true }),
    callback = marks.setup,
  })
  vim.api.nvim_create_user_command("Linear", function(command)
    M.open(command.args)
  end, { nargs = "?", desc = "Linear issues; cycle, cycles, or one issue: ABC-123 or its link" })
  vim.api.nvim_create_user_command("LinearRefresh", M.refresh, {
    desc = "Fetch the open Linear page again",
  })
end

return M
