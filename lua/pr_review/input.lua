-- The compose box: a Markdown scratch buffer for a comment, a reply, an edit or a review summary. The title says what
-- is being written and the footer how to finish: <C-s> or :w saves, <esc><esc> (or <esc> and q in normal mode) cancels,
-- asking first when there is typed text. Leaving the box with typed text keeps it open. With `choices`, the footer also
-- shows a choice (the review event) that <Tab> in normal mode or <C-t> changes.
--
-- Where the box goes is a host's business. With an `anchor` (a row of a window of the review tab) the box opens inline
-- under that row (pr_review.inline_input); with no anchor, or when the anchor cannot hold a box, it is a bordered float
-- in the middle of the screen. Both run the same text handling here.
local M = {}

M.SAVE_HINT = "<C-s> or :w save · <esc><esc> or q cancel"
M.DISCARD = "Discard the text"
M.KEEP = "Keep editing"

local count = 0

-- The footer text for the window: the choice row, if any, then how to finish.
function M.footer(opts, choice)
  local parts = {}
  if opts.choices then
    local labels = {}
    for i, label in ipairs(opts.choices) do
      labels[#labels + 1] = i == choice and ("[" .. label .. "]") or label
    end
    parts[#parts + 1] = table.concat(labels, "  ") .. "  (<Tab> changes)"
  end
  parts[#parts + 1] = opts.save_hint or M.SAVE_HINT
  return " " .. table.concat(parts, " · ") .. " "
end

-- The title for the current choice.
function M.title(opts, choice)
  return opts.title_for and opts.title_for(choice) or opts.title
end

local function resolve(value, choice)
  if type(value) == "function" then
    return value(choice)
  end
  return value
end

-- The centered float: wide enough for the footer, so the way to finish is never cut off.
local popup = {}

function popup.open(buf, opts, choice)
  local width = math.max(
    math.min(100, vim.o.columns - 8),
    math.min(vim.fn.strdisplaywidth(M.footer(opts, choice)) + 2, vim.o.columns - 4),
    20
  )
  local height = math.max(math.min(14, vim.o.lines - 8), 3)
  return vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " " .. M.title(opts, choice) .. " ",
    title_pos = "center",
    footer = M.footer(opts, choice),
    footer_pos = "center",
  })
end

function popup.update(win, opts, choice)
  vim.api.nvim_win_set_config(win, {
    title = " " .. M.title(opts, choice) .. " ",
    title_pos = "center",
    footer = M.footer(opts, choice),
    footer_pos = "center",
  })
end

-- The compose box that is open, as { buf, win = function, ctl }, or nil.
local current

function M.active()
  if current and not current.ctl.done() and vim.api.nvim_win_is_valid(current.win()) then
    return current
  end
  current = nil
  return nil
end

-- Keeps an open box with typed text: focuses it, says to finish it, and returns it. With `tab`, only a box of that tab
-- page. Returns nil when nothing typed is at stake.
function M.hold(tab)
  local box = M.active()
  if not (box and box.ctl.typed()) then
    return nil
  end
  if tab and vim.api.nvim_win_get_tabpage(box.win()) ~= tab then
    return nil
  end
  vim.api.nvim_set_current_win(box.win())
  vim.notify(
    "PR review: finish or cancel the box that is open first (<C-s> saves, <esc><esc> cancels)",
    vim.log.levels.WARN
  )
  return box
end

-- opts: { title, initial = string|nil, allow_empty = boolean, choices = { label, ... }|nil, choice = index|nil,
-- save_hint = string|nil, append = boolean|nil (start typing after `initial`), title_for = function(choice)|nil (the
-- title for the current choice, drawn again when it changes), allow_empty = boolean|function(choice)|nil, empty_message =
-- string|function(choice)|nil (what to say when an empty text is refused), anchor = { win, row, indent = columns|nil,
-- origin = window|nil }|nil (open under `row` of `win`, see pr_review.inline_input; `origin` is where focus returns) }.
-- Calls `on_submit(text, choice)` with the trimmed text and the chosen index.
function M.open(opts, on_submit)
  -- One compose box at a time: an open one with typed text is kept and focused, an untouched one is replaced.
  local kept = M.hold()
  if kept then
    return kept.buf, kept.win()
  end
  local other = M.active()
  if other then
    other.ctl.close(false)
  end
  if opts.anchor then
    local buf, win = require("pr_review.inline_input").open(opts, on_submit)
    if buf then
      return buf, win
    end
  end
  return M.run(opts, on_submit, popup)
end

-- The compose box on a host: `host.open(buf, opts, choice, ctl)` returns the window, `host.update(win, opts, choice)`
-- draws the title and footer again after a new choice, and the optional `host.release()` runs once the window is gone.
-- `ctl` has `typed()`, `text()`, `done()` and `close(back)`, for a host that needs to ask about or end the box.
function M.run(opts, on_submit, host)
  count = count + 1
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  pcall(vim.api.nvim_buf_set_name, buf, ("pr-review://compose/%d"):format(count))
  local initial = opts.initial or ""
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(initial, "\n", { plain = true }))
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].modified = false
  local choice = opts.choice or 1
  local origin = opts.anchor and opts.anchor.origin or vim.api.nvim_get_current_win()

  local win
  local done, asking = false, false
  local function text()
    return vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
  end
  local function typed()
    return vim.api.nvim_buf_is_valid(buf) and text() ~= "" and text() ~= vim.trim(initial)
  end
  local ctl
  -- Runs once the window is gone, however it went (Neovim does not report a window closed from inside a `:write`).
  local released, closed = false, nil
  local function release()
    done = true
    if closed then
      pcall(vim.api.nvim_del_autocmd, closed)
      closed = nil
    end
    if current and current.ctl == ctl then
      current = nil
    end
    if not released then
      released = true
      if host.release then
        host.release()
      end
    end
  end
  -- `back` returns to the window the compose window was opened from, after a save or a cancel.
  local function close(back)
    done = true
    vim.cmd("stopinsert")
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    release()
    if back and vim.api.nvim_win_is_valid(origin) then
      vim.api.nvim_set_current_win(origin)
    end
  end
  ctl = {
    typed = typed,
    text = text,
    close = close,
    done = function()
      return done
    end,
  }
  win = host.open(buf, opts, choice, ctl)
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  current = {
    buf = buf,
    ctl = ctl,
    win = function()
      return win
    end,
  }

  local function save()
    if done then
      return
    end
    local body = text()
    if body == "" and not resolve(opts.allow_empty, choice) then
      vim.notify(
        "PR review: " .. (resolve(opts.empty_message, choice) or "the text is empty, nothing saved"),
        vim.log.levels.WARN
      )
      return
    end
    close(true)
    vim.schedule(function()
      on_submit(body, choice)
    end)
  end
  local function cancel()
    if done or asking then
      return
    end
    if not typed() then
      return close(true)
    end
    asking = true
    vim.ui.select({ M.DISCARD, M.KEEP }, { prompt = "Discard what you typed?" }, function(answer)
      asking = false
      if answer == M.DISCARD then
        close(true)
        vim.notify("PR review: discarded, nothing saved", vim.log.levels.INFO)
      elseif vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_set_current_win(win)
      end
    end)
  end
  local function cycle(step)
    if not opts.choices then
      return
    end
    choice = (choice - 1 + step) % #opts.choices + 1
    if vim.api.nvim_win_is_valid(win) then
      host.update(win, opts, choice)
    end
  end

  vim.api.nvim_create_autocmd("BufWriteCmd", { buffer = buf, callback = save })
  closed = vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = release,
  })
  -- Leaving an untouched window closes it; with typed text it stays open to come back to.
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if not done and not asking and not typed() then
          close()
        end
      end)
    end,
  })
  local function map(modes, lhs, fn, desc)
    vim.keymap.set(modes, lhs, fn, { buffer = buf, nowait = true, desc = "PR review: " .. desc })
  end
  map("n", "q", cancel, "cancel")
  map("n", "<esc>", cancel, "cancel")
  map({ "n", "i" }, "<C-s>", save, "save")
  if opts.choices then
    map("n", "<Tab>", function()
      cycle(1)
    end, "next choice")
    map("n", "<S-Tab>", function()
      cycle(-1)
    end, "previous choice")
    map({ "n", "i" }, "<C-t>", function()
      cycle(1)
    end, "next choice")
  end
  if initial == "" then
    vim.cmd("startinsert")
  elseif opts.append then
    -- Typing goes after the text that is already there, such as a quote.
    local last = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_win_set_cursor(
      win,
      { last, #vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] }
    )
    vim.cmd("startinsert!")
  end
  return buf, win
end

return M
