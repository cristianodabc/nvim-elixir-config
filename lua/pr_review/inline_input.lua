-- The inline compose box, like GitHub's: it opens right under the row it is about and the lines below move down
-- instead of being covered. There is no centered popup and nothing is dimmed.
--
--   row of the anchor window     the code line, thread or comment the box belongs to
--   [thread virtual lines]       whatever is already drawn under that row stays above the box
--   title row                    a virtual line: what is being written
--   editable rows                a borderless float laid over virtual lines reserved for it; it grows with the text up
--                                to MAX_HEIGHT rows, then scrolls
--   footer rows                  virtual lines: how to save or cancel (and the outcome choice), wrapped to the width
--   next row of the anchor       pushed down by all of the above
--
-- The reserved rows are an extmark under the anchor row in the anchor window's buffer, made after the buffer's other
-- virtual lines so it comes last. The float is positioned from where that row is on screen, so it follows a scroll or a
-- resize and hides while its row is out of view. The box closes and takes its reserved rows with it on save, cancel,
-- another view in the window, a redraw of the buffer (a refresh) and when the window or the review tab goes away; typed
-- text of a box that is closed that way is kept in the unnamed register. One box at a time: a second compose focuses the
-- open one when it has typed text, and replaces it when it is untouched. The text handling, keys and the `on_submit`
-- contract are pr_review.input's; this is only where the box lives.
local input = require("pr_review.input")

local M = {}

M.NS = vim.api.nvim_create_namespace("pr_review.inline")
M.MIN_HEIGHT = 3 -- editable rows of an empty box
M.MAX_HEIGHT = 12 -- editable rows before the box scrolls
M.MIN_TEXT_WIDTH = 30 -- narrowest text area of an anchor window that holds a box
M.MIN_WINDOW_HEIGHT = 10 -- shortest anchor window that holds a box

-- The open box: { win, buf, awin, abuf, row, indent, height, total, width, mark, opts, choice, ctl, group }.
local box

local function valid(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win)
end

local function valid_buf(buf)
  return buf ~= nil and vim.api.nvim_buf_is_valid(buf)
end

-- The open box, or nil.
function M.current()
  if box and valid(box.win) and not box.ctl.done() then
    return box
  end
  return nil
end

-- True when `anchor` ({ win, row, indent }) can hold a box: a window of the current tab page, a row that exists, and
-- room for the title, a few editable rows and the footer.
function M.fits(anchor)
  if type(anchor) ~= "table" or not valid(anchor.win) or type(anchor.row) ~= "number" then
    return false
  end
  if vim.api.nvim_win_get_tabpage(anchor.win) ~= vim.api.nvim_get_current_tabpage() then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(anchor.win)
  if anchor.row < 1 or anchor.row > vim.api.nvim_buf_line_count(buf) then
    return false
  end
  local info = vim.fn.getwininfo(anchor.win)[1]
  return info.height >= M.MIN_WINDOW_HEIGHT
    and info.width - info.textoff - (anchor.indent or 0) >= M.MIN_TEXT_WIDTH
end

local function text_width(B)
  local info = vim.fn.getwininfo(B.awin)[1]
  return math.max(info.width - info.textoff - B.indent, 10), info
end

-- `text` cut into rows of at most `width` columns, at spaces where it can.
local function wrap(text, width)
  local rows, row = {}, ""
  for word in text:gmatch("%S+") do
    while vim.fn.strdisplaywidth(word) > width do
      if row ~= "" then
        rows[#rows + 1], row = row, ""
      end
      rows[#rows + 1] = vim.fn.strcharpart(word, 0, width)
      word = vim.fn.strcharpart(word, width)
    end
    if row == "" then
      row = word
    elseif vim.fn.strdisplaywidth(row .. " " .. word) <= width then
      row = row .. " " .. word
    else
      rows[#rows + 1], row = row, word
    end
  end
  if row ~= "" or #rows == 0 then
    rows[#rows + 1] = row
  end
  return rows
end

local function truncate(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  return vim.fn.strcharpart(text, 0, math.max(width - 1, 1)) .. "…"
end

-- The virtual lines to reserve: the title, one blank row per editable row, then the footer.
local function chrome(B)
  local width = text_width(B)
  local pad = string.rep(" ", B.indent)
  local title = truncate(" " .. (input.title(B.opts, B.choice) or "") .. " ", width)
  local lines = { { { pad, "" }, { title, "PRReviewComposeTitle" } } }
  for _ = 1, B.height do
    lines[#lines + 1] = { { "", "" } }
  end
  for _, row in ipairs(wrap(input.footer(B.opts, B.choice), width)) do
    lines[#lines + 1] = { { pad, "" }, { row, "PRReviewComposeHint" } }
  end
  B.total, B.width = #lines, width
  return lines
end

-- The most editable rows the anchor window leaves room for.
local function max_height(B)
  local info = vim.fn.getwininfo(B.awin)[1]
  return math.max(M.MIN_HEIGHT, math.min(M.MAX_HEIGHT, info.height - 7))
end

-- How many screen rows come before the box from the first row of the anchor row: the row's own screen rows (more than
-- one when it wraps) and the virtual lines other marks put under it, such as a thread. The box comes after them because
-- its mark is made last. (`nvim_win_text_height` leaves out virtual lines under the last row of its range.)
local function rows_before(B)
  local rows =
    vim.api.nvim_win_text_height(B.awin, { start_row = B.row - 1, end_row = B.row - 1 }).all
  local marks = vim.api.nvim_buf_get_extmarks(
    B.abuf,
    -1,
    { B.row - 1, 0 },
    { B.row - 1, -1 },
    { details = true }
  )
  for _, mark in ipairs(marks) do
    local details = mark[4]
    if details.ns_id ~= M.NS and details.virt_lines and not details.virt_lines_above then
      rows = rows + #details.virt_lines
    end
  end
  return rows
end

-- Scrolls the anchor window until the whole box is on screen, while the anchor row stays in view.
local function reveal(B)
  local info = vim.fn.getwininfo(B.awin)[1]
  local grid = info.height + info.winbar
  for _ = 1, 200 do
    local pos = vim.fn.screenpos(B.awin, B.row, 1)
    if pos.row == 0 then
      return
    end
    local first = pos.row - info.winrow
    if first + rows_before(B) + B.total - 1 <= grid - 1 or first <= info.winbar then
      return
    end
    vim.api.nvim_win_call(B.awin, function()
      vim.cmd("normal! \5")
    end)
    -- Where a row is on screen is only known after the window is drawn again.
    vim.cmd("redraw")
  end
end

-- Puts the float over the reserved rows. It hides while the anchor row is off screen, and shows only as many rows as
-- fit when the window ends in the middle of the box.
local function place(B)
  if not (valid(B.win) and valid(B.awin)) then
    return
  end
  local width, info = text_width(B)
  local shown = vim.api.nvim_win_get_buf(B.awin) == B.abuf
  local pos = shown and vim.fn.screenpos(B.awin, B.row, 1) or { row = 0 }
  if pos.row == 0 and shown and vim.api.nvim_get_current_win() == B.win then
    -- Typing in a box that scrolled away: bring it back rather than type blind.
    vim.api.nvim_win_call(B.awin, function()
      vim.fn.winrestview({ topline = B.row })
    end)
    vim.cmd("redraw")
    reveal(B)
    pos = vim.fn.screenpos(B.awin, B.row, 1)
  end
  -- Screen coordinates, not the window's: Neovim 0.12 adds the window's offset again each time a float that is
  -- relative to a window is configured again.
  local cfg = {
    relative = "editor",
    col = info.wincol - 1 + info.textoff + B.indent,
    width = width,
    hide = true,
  }
  if pos.row > 0 then
    -- `pos.row` is the anchor row's first screen row, 1-based, so it is also the 0-based row just under it. The box's
    -- title row comes after the rows before it, and the editable rows start right under the title.
    local top = pos.row + rows_before(B)
    local room = (info.winrow - 1) + info.winbar + info.height - top
    if room >= 1 then
      cfg.row, cfg.height, cfg.hide = top, math.min(B.height, room), false
    end
  end
  if cfg.hide then
    cfg.row, cfg.height = 0, B.height
  end
  vim.api.nvim_win_set_config(B.win, cfg)
end

-- Reserves the rows again under the anchor row, as the last virtual lines there, and places the float.
local function rebuild(B)
  if not valid_buf(B.abuf) or B.row > vim.api.nvim_buf_line_count(B.abuf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(B.abuf, M.NS, 0, -1)
  vim.api.nvim_buf_set_extmark(B.abuf, M.NS, B.row - 1, 0, { virt_lines = chrome(B) })
  place(B)
end

-- Makes the box as tall as its text asks, up to the most it may be.
local function grow(B)
  if not valid(B.win) then
    return
  end
  local text = vim.api.nvim_win_text_height(B.win, {}).all
  local want = math.max(M.MIN_HEIGHT, math.min(text, max_height(B)))
  if want ~= B.height then
    B.height = want
    rebuild(B)
    reveal(B)
  end
  place(B)
  if text <= want then
    vim.api.nvim_win_call(B.win, function()
      vim.fn.winrestview({ topline = 1 })
    end)
  end
end

-- Draws the reserved rows and the float again: after a thread under the anchor row was folded or unfolded, which
-- redraws the virtual lines there.
function M.relayout(buf)
  if M.current() and (buf == nil or box.abuf == buf) then
    rebuild(box)
  end
end

-- Closes the box without a save or a cancel, because what it was under changed. Typed text goes to the unnamed register.
local function dismiss(B, why)
  if box ~= B or B.ctl.done() then
    return
  end
  if B.ctl.typed() then
    vim.fn.setreg('"', B.ctl.text())
    vim.notify(
      ('PR review: the comment box closed (%s); what you typed is in the " register'):format(why),
      vim.log.levels.WARN
    )
  end
  B.ctl.close(vim.api.nvim_get_current_win() == B.win)
end

-- Closes the open box for `why`, e.g. when the review tab closes; with `awin`, only a box under that window. Returns true
-- when there was one.
function M.dismiss(why, awin)
  local B = M.current()
  if B and (awin == nil or B.awin == awin) then
    dismiss(B, why or "it was closed")
    return true
  end
  return false
end

local function release(B)
  if valid_buf(B.abuf) then
    vim.api.nvim_buf_clear_namespace(B.abuf, M.NS, 0, -1)
  end
  pcall(vim.api.nvim_del_augroup_by_id, B.group)
  if box == B then
    box = nil
  end
end

-- Watches what the box depends on and closes it, or draws it again, when that changes.
local function watch(B)
  local group = vim.api.nvim_create_augroup("PRReviewInline" .. B.buf, { clear = true })
  B.group = group
  local function on(event, opts, fn)
    opts.group, opts.callback = group, fn
    vim.api.nvim_create_autocmd(event, opts)
  end
  on({ "TextChanged", "TextChangedI", "TextChangedP" }, { buffer = B.buf }, function()
    grow(B)
  end)
  on({ "WinScrolled", "WinResized", "VimResized" }, {}, function()
    if text_width(B) ~= B.width then
      rebuild(B)
    else
      place(B)
    end
  end)
  -- The window shows another view: the row the box was under is not on screen any more.
  on("BufWinLeave", { buffer = B.abuf }, function()
    vim.schedule(function()
      if valid(B.awin) and vim.api.nvim_win_get_buf(B.awin) ~= B.abuf then
        dismiss(B, "the view changed")
      end
    end)
  end)
  on("WinClosed", { pattern = tostring(B.awin) }, function()
    vim.schedule(function()
      dismiss(B, "the window closed")
    end)
  end)
  on({ "BufWipeout", "BufDelete" }, { buffer = B.abuf }, function()
    vim.schedule(function()
      dismiss(B, "the buffer closed")
    end)
  end)
  -- Any change of the buffer text is a redraw (a refresh): the row may be somewhere else now.
  vim.api.nvim_buf_attach(B.abuf, false, {
    on_lines = function()
      if box ~= B then
        return true
      end
      vim.schedule(function()
        dismiss(B, "the page was redrawn")
      end)
    end,
  })
end

local function host(anchor)
  local B = {
    awin = anchor.win,
    abuf = vim.api.nvim_win_get_buf(anchor.win),
    row = anchor.row,
    indent = anchor.indent or 0,
    height = M.MIN_HEIGHT,
  }
  local h = {}

  function h.open(buf, opts, choice, ctl)
    B.buf, B.opts, B.choice, B.ctl = buf, opts, choice, ctl
    -- A collapsed file hides its rows, and the box with them.
    vim.api.nvim_win_call(B.awin, function()
      if vim.fn.foldclosed(B.row) ~= -1 then
        pcall(vim.cmd, ("%dfoldopen"):format(B.row))
      end
    end)
    B.win = vim.api.nvim_open_win(buf, true, {
      relative = "editor",
      row = 0,
      col = 0,
      width = (text_width(B)),
      height = B.height,
      style = "minimal",
      border = "none",
    })
    vim.wo[B.win].wrap = true
    vim.wo[B.win].linebreak = true
    vim.wo[B.win].statuscolumn = ""
    vim.wo[B.win].winhighlight = "Normal:PRReviewCompose,EndOfBuffer:PRReviewCompose"
    box = B
    B.height =
      math.max(M.MIN_HEIGHT, math.min(vim.api.nvim_win_text_height(B.win, {}).all, max_height(B)))
    rebuild(B)
    reveal(B)
    place(B)
    watch(B)
    return B.win
  end

  function h.update(_, opts, choice)
    B.opts, B.choice = opts, choice
    rebuild(B)
  end

  function h.release()
    release(B)
  end

  return h
end

-- Opens the box under `opts.anchor`. Returns the buffer and window, or nil when the anchor cannot hold a box (the caller
-- then uses the centered float).
function M.open(opts, on_submit)
  if not M.fits(opts.anchor) then
    return nil
  end
  return input.run(opts, on_submit, host(opts.anchor))
end

return M
