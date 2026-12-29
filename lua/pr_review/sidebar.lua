-- The collapsible file panel. Hiding it closes the panel's window (its buffer stays, with the cursor and scroll the panel
-- had), so the diff or the active view takes the full width; showing it opens a window of the panel's width on the left
-- again. Whether it is showing is whether the window exists, so the choice lasts as long as the review tab and across
-- tab switches, and closing the window by hand counts as hiding it.
local hints = require("pr_review.hints")
local panel = require("pr_review.panel")

local M = {}

local function view()
  return require("pr_review.view")
end

local function visible(S)
  return S.panel_win ~= nil and vim.api.nvim_win_is_valid(S.panel_win)
end

M.visible = visible

-- Where the panel's cursor and scroll were the last time the panel had the focus (a `winsaveview()`), or nil before
-- that. The panel cursor follows the file under the diff cursor while the focus is elsewhere, so this is what puts it
-- back on the line it left.
function M.spot(S)
  if visible(S) and vim.api.nvim_get_current_win() == S.panel_win then
    return vim.api.nvim_win_call(S.panel_win, vim.fn.winsaveview)
  end
  return S.panel_view
end

-- Puts the panel back on a spot from `spot`, now when it is showing and when the focus next enters it.
function M.restore(S, spot)
  if not spot then
    return
  end
  S.panel_view = spot
  if visible(S) then
    vim.api.nvim_win_call(S.panel_win, function()
      vim.fn.winrestview(spot)
    end)
  end
end

-- Leaving the panel remembers its spot; entering it again, by any route, goes back there.
function M.track(S)
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = S.panel_buf,
    callback = function()
      if vim.api.nvim_get_current_win() == S.panel_win then
        S.panel_view = vim.fn.winsaveview()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    buffer = S.panel_buf,
    callback = function()
      if S.panel_view and vim.api.nvim_get_current_win() == S.panel_win then
        vim.fn.winrestview(S.panel_view)
      end
    end,
  })
end

-- The text of the diff's virtual thread lines is wrapped to the window, which just changed width.
local function redraw_threads(S)
  if S.pr and S.placed and S.page == "files" then
    view().draw_threads(S)
  end
end

function M.hide(S)
  if not visible(S) then
    return
  end
  local win = S.panel_win
  S.panel_view = M.spot(S) or vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local focused = vim.api.nvim_get_current_win() == win
  vim.api.nvim_win_close(win, true)
  S.panel_win = nil
  if focused and vim.api.nvim_win_is_valid(S.main_win) then
    vim.api.nvim_set_current_win(S.main_win)
  end
  redraw_threads(S)
  hints.update(S)
  vim.notify("PR review: sidebar hidden, gb shows it again")
end

function M.show(S)
  if visible(S) or not vim.api.nvim_buf_is_valid(S.panel_buf) then
    return
  end
  local v = view()
  local win = vim.api.nvim_open_win(S.panel_buf, false, {
    split = "left",
    win = -1,
    width = panel.WIDTH + v.NUMBER_WIDTH,
  })
  S.panel_win = win
  v.set_win(
    win,
    vim.tbl_extend(
      "force",
      v.WIN_OPTS,
      { relativenumber = S.relative, winfixwidth = true, foldenable = false }
    )
  )
  M.restore(S, S.panel_view)
  redraw_threads(S)
  hints.update(S)
  vim.notify("PR review: sidebar shown")
end

-- Hides the sidebar when it is showing, shows it when it is not.
function M.toggle(S)
  if visible(S) then
    M.hide(S)
  else
    M.show(S)
  end
end

return M
