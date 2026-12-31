-- What is under the cursor in the review tab, so the hint line, the action menu and every key agree on what applies
-- there. A context is { where = "main"|"panel", page, row, kind, file, threads, open, pending, own, first, last }:
--   page: the view the main window shows: "files", "commit", "conversation", "commits" or "checks".
--   kind: "code", "header", "hunk", "note", "blank" in the diff; "file", "thread", "status" in the panel; "body",
--   "comment", "review", "thread", "merge_action" (a merge box row, with `action`) in the Conversation view; "commit" and "check" in their lists; or "none".
--   threads: the threads on the row; open: those other people can see (not only the viewer's pending ones);
--   pending: the viewer's pending comments there, as { thread, comment }; own: all the viewer's comments there, pending
--   or submitted, as { thread, comment } (`issue = true` and no thread for a comment on the pull request itself);
--   first/last: a selected range of rows. `url`: where the browser key goes; `commit` and `comment`: the item.
--   issue: on Conversation, the issue or pull request reference `<cr>` opens on the issue screen ({ owner, name,
--   number }): a Linked row's issue, or a `#12`, `owner/name#12` or issue link under the cursor (anywhere on an event
--   row that names one).
local cards = require("pr_review.cards")
local issue_ref = require("pr_review.issue_ref")
local review = require("pr_review.review")

local M = {}

local function with_threads(ctx, list)
  ctx.threads = list
  ctx.open = {}
  for _, thread in ipairs(list) do
    if not thread.pending then
      ctx.open[#ctx.open + 1] = thread
    end
  end
  ctx.pending = review.pending_comments(list)
  ctx.own = review.own_comments(list)
  return ctx
end

-- The reference on Conversation row `row` at byte column `col`, other than the pull request itself.
local function issue_at(S, item, row, col)
  local repo = { owner = S.pr.owner, name = S.pr.name }
  if item.issue then
    return { owner = repo.owner, name = repo.name, number = item.issue }
  end
  local buf = S.page_bufs and S.page_bufs.conversation
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  local built = S.page_built and S.page_built.conversation
  line, col = cards.unwrap(built and built.sources and built.sources[row], line, col)
  local ref = line and issue_ref.at(line, col or -1, repo, item.kind == "event")
  if
    ref
    and not (ref.owner == repo.owner and ref.name == repo.name and ref.number == S.pr.number)
  then
    return ref
  end
end

-- The context of a row of the Conversation, Commits and Checks views, or of the commit diff.
local function page_context(S, ctx, row)
  if ctx.page == "commit" then
    -- The commit's files are not the pull request's, so there is no file, thread or comment here.
    local commit = S.commit and S.commit.current
    ctx.commit, ctx.url = commit, commit and commit.url
    local info = S.commit and S.commit.layout and S.commit.layout.rows[row]
    ctx.kind = info and info.kind or "none"
    return ctx
  end
  local built = S.page_built and S.page_built[ctx.page]
  local item = built and built.items[row]
  if not item then
    return ctx
  end
  ctx.kind = item.kind
  if ctx.page == "conversation" then
    ctx.issue = issue_at(S, item, row, ctx.col)
  end
  if item.kind == "thread" then
    local thread = S.pr.threads[item.thread]
    ctx.file = thread.file
    return with_threads(ctx, { thread })
  elseif item.kind == "comment" then
    ctx.comment, ctx.url = item.comment, item.comment.url
    if item.comment.mine then
      ctx.own = { { comment = item.comment, issue = true } }
    end
  elseif item.kind == "review" then
    ctx.review, ctx.url = item.review, item.review.url
  elseif item.kind == "merge_action" then
    ctx.action, ctx.url = item.action, S.pr.url
  elseif item.kind == "commit" then
    ctx.commit, ctx.url = item.commit, item.commit.url
  elseif item.kind == "check" then
    ctx.check, ctx.url = item.check, item.check.url
  else
    ctx.url = S.pr.url
  end
  return ctx
end

-- The context at `row` of `win`, which is the main or the panel window of session `S`. On the cursor's row `col` is the
-- cursor's column, so a reference under it is found.
function M.at(S, win, row)
  local ctx =
    { row = row, kind = "none", page = "files", threads = {}, open = {}, pending = {}, own = {} }
  if win and vim.api.nvim_win_is_valid(win) then
    local cursor = vim.api.nvim_win_get_cursor(win)
    if cursor[1] == row then
      ctx.col = cursor[2]
    end
  end
  if not S.pr or not S.layout then
    ctx.where = win == S.panel_win and "panel" or "main"
    return ctx
  end
  if win == S.panel_win then
    ctx.where = "panel"
    local item = S.panel_built and S.panel_built.items[row]
    if not item then
      return ctx
    end
    ctx.kind = item.kind == "comment" and "thread" or item.kind
    ctx.file = item.file
    if item.thread then
      local thread = S.pr.threads[item.thread]
      ctx.file = thread.file
      with_threads(ctx, { thread })
    end
    return ctx
  end
  ctx.where = "main"
  ctx.page = S.page or "files"
  if ctx.page ~= "files" then
    return page_context(S, ctx, row)
  end
  local info = S.layout.rows[row]
  if not info then
    return ctx
  end
  ctx.kind = info.kind
  ctx.file = info.file
  local list = {}
  for _, t in ipairs(S.placed and S.placed[row] or {}) do
    list[#list + 1] = S.pr.threads[t]
  end
  return with_threads(ctx, list)
end

-- The context at the cursor of the current window, or nil when it is not one of the session's windows.
function M.current(S)
  local win = vim.api.nvim_get_current_win()
  if win ~= S.main_win and win ~= S.panel_win then
    return nil
  end
  return M.at(S, win, vim.api.nvim_win_get_cursor(win)[1])
end

-- True when every open thread in the context is resolved, so the resolve key would unresolve.
function M.all_resolved(ctx)
  if #ctx.open == 0 then
    return false
  end
  for _, thread in ipairs(ctx.open) do
    if not thread.resolved then
      return false
    end
  end
  return true
end

return M
