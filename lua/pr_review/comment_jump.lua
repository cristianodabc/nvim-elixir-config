-- Goes to the comment a GitHub notification points at, in an open review: a comment on the pull request puts the cursor
-- on its card in Conversation, an inline review comment goes to its thread in the diff (where `<cr>` on a thread pointer
-- goes). The comment is looked up in what the review already read, so this makes no request of its own. `parse` and the
-- two finders are pure.
local M = {}

-- The comment a notification's `latest_comment_url` (a REST API URL) names: { kind = "conversation", id } for a comment on
-- the pull request, { kind = "review", id } for an inline review comment; nil for any other URL.
function M.parse(url)
  url = url or ""
  local id = url:match("/issues/comments/(%d+)$")
  if id then
    return { kind = "conversation", id = tonumber(id) }
  end
  id = url:match("/pulls/comments/(%d+)$")
  if id then
    return { kind = "review", id = tonumber(id) }
  end
end

-- The index in `pr.threads` of the thread that holds review comment `id`, or nil.
function M.thread_of(pr, id)
  for t, thread in ipairs(pr.threads) do
    for _, comment in ipairs(thread.comments) do
      if comment.database_id == id then
        return t
      end
    end
  end
end

-- The first row of the Conversation card of the pull request comment `id`, or nil. A card's URL ends in
-- `#issuecomment-<id>`.
function M.card_row(built, id)
  local suffix = "#issuecomment-" .. id
  for row = 1, #built.lines do
    local item = built.items[row]
    local url = item and item.kind == "comment" and item.comment.url
    if url and url:sub(-#suffix) == suffix then
      return row
    end
  end
end

local GONE = "it was deleted or is not on this page"

-- Goes to the comment `ref` (from `parse`) in the review session `S`, then calls `cb(true)`; or calls `cb(false, why)`
-- with the reason in plain words and leaves the review as it is.
function M.go(S, ref, cb)
  if ref.kind == "review" then
    local t = M.thread_of(S.pr, ref.id)
    if not t then
      return cb(false, GONE)
    end
    local thread = S.pr.threads[t]
    if not thread.row then
      return cb(false, "its file is not in the diff")
    end
    require("pr_review.view").goto_row(S, thread.row)
    return cb(true)
  end
  local pages = require("pr_review.pages")
  pages.show(S, "conversation")
  pages.when_loaded(S, "conversation", function(err)
    if err then
      return cb(false, "the conversation did not load")
    end
    local built = S.page_built.conversation
    local row = built and M.card_row(built, ref.id)
    if not row or not vim.api.nvim_win_is_valid(S.main_win) then
      return cb(false, GONE)
    end
    vim.api.nvim_set_current_win(S.main_win)
    pcall(vim.api.nvim_win_set_cursor, S.main_win, { row, 0 })
    vim.cmd("normal! zz")
    cb(true)
  end)
end

return M
