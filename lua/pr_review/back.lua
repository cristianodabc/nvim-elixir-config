-- Going back to the review from a file `o` opened, and from anywhere else. The last review is remembered globally, not in
-- the review tab, so it survives the tab: `go` (the `gR` and `<leader>gvB` keys in every buffer `o` opens, and the
-- `:PRReviewBack` command) switches to the review tab while it exists, and when it was closed opens the same pull request
-- again in the same view and on the same file. That opens a new tab and reads the pull request from GitHub again.
local M = {}

-- { key, target = { owner, name, number }, page, spot, panel } of the review last opened, left or used by `o`; nil
-- before any.
M.last = nil

local function view()
  return require("pr_review.view")
end

local function notify(text, level)
  vim.notify("PR review: " .. text, level or vim.log.levels.INFO)
end

-- Remembers the review session `S`: which pull request, which view, and which file the cursor is on. Called when a
-- review opens, before `o` leaves it, and when its tab closes (the cursor is still readable then).
function M.remember(S)
  if not (S and S.key and S.target) then
    return
  end
  local old = M.last and M.last.key == S.key and M.last or {}
  local page = (S.page == "commit" and "commits") or S.page or "files"
  local spot = page == "files" and view().cursor_spot(S) or nil
  M.last = {
    key = S.key,
    target = { owner = S.target.owner, name = S.target.name, number = S.target.number },
    page = page,
    spot = spot or (page == "files" and old.spot or nil),
    panel = require("pr_review.sidebar").spot(S) or old.panel,
  }
end

-- Puts a session that has just been drawn back on the view, file and panel line that were remembered.
local function restore(last, S)
  local pages = require("pr_review.pages")
  require("pr_review.sidebar").restore(S, last.panel)
  if last.page ~= "files" then
    pages.show(S, last.page)
    return
  end
  for i, file in ipairs(S.pr.files) do
    if last.spot and file.path == last.spot.path then
      local section = S.layout.sections[i]
      view().goto_row(S, math.min(section.header + last.spot.offset, section.last))
      return
    end
  end
end

-- Switches to the review tab, or opens the same pull request again when the tab is gone.
function M.go()
  local last = M.last
  if not last then
    return notify("no review to go back to: open one with <leader>gvv", vim.log.levels.WARN)
  end
  local S = view().sessions[last.key]
  if S and S.tab and vim.api.nvim_tabpage_is_valid(S.tab) then
    vim.api.nvim_set_current_tabpage(S.tab)
    if view().valid_win(S.main_win) then
      vim.api.nvim_set_current_win(S.main_win)
    end
    return
  end
  notify(("the review tab of %s was closed: opening it again"):format(last.key))
  local arg = ("%s/%s#%d"):format(last.target.owner, last.target.name, last.target.number)
  require("pr_review").open(arg, function(err)
    local opened = view().sessions[last.key]
    if not err and opened and opened.pr then
      restore(last, opened)
    end
  end, { page = last.page })
end

return M
