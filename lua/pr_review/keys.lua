-- Buffer-local keys for the review tab, generated from the key table (pr_review.keymap), and the mouse: a click on a
-- file or thread in the panel goes to it, a click on the Review line opens the submit step, and a click on a thread's
-- first line in the diff folds or unfolds it.
local keymap = require("pr_review.keymap")
local view = require("pr_review.view")

local M = {}

-- Runs after a left click, once Neovim has moved the cursor to the clicked spot.
function M.click(S)
  if not S.pr or not S.layout then
    return
  end
  local pos = vim.fn.getmousepos()
  if pos.winid == S.panel_win then
    local ctx = require("pr_review.context").at(S, S.panel_win, pos.line)
    if ctx.kind == "file" or ctx.kind == "thread" or ctx.kind == "status" then
      view.jump(S, ctx)
    end
  elseif pos.winid == S.main_win and S.page == "files" then
    local thread = view.thread_at_screen(S, pos.line, pos.screenrow)
    if thread then
      S.folded[thread.id] = not S.folded[thread.id] or nil
      view.draw_threads(S)
    end
  end
end

local function mouse(S, buf)
  vim.keymap.set("n", "<LeftRelease>", function()
    M.click(S)
  end, {
    buffer = buf,
    silent = true,
    desc = "PR review: open the clicked file or thread, submit from the Review line, fold a clicked thread",
  })
end

function M.setup(S)
  keymap.apply(S, "main")
  keymap.apply(S, "panel")
  mouse(S, S.buf)
  mouse(S, S.panel_buf)
end

return M
