-- The views of the review tab. Files changed is the diff buffer the tab is built with; Conversation, Commits and Checks
-- each get their own scratch buffer, shown in the same window by swapping it in, so each keeps its cursor and window
-- options. A new tab shows the `start_page` view once the pull request is drawn (pr_review.view). The data of those
-- three is fetched when the view is first opened (Files changed never waits for it) and kept until a refresh. A fourth buffer shows one commit's diff (pr_review.commit_diff). The tab
-- strip above the window (pr_review.tabs) names the view that is showing.
local api = require("pr_review.api")
local checks = require("pr_review.checks")
local commits = require("pr_review.commits")
local conversation = require("pr_review.conversation")
local hints = require("pr_review.hints")
local inline_input = require("pr_review.inline_input")
local panel = require("pr_review.panel")
local tabs = require("pr_review.tabs")

local M = {}

M.NS = {
  page = vim.api.nvim_create_namespace("pr_review.page"),
  strip = vim.api.nvim_create_namespace("pr_review.strip"),
}

-- The views that load their data when first opened.
M.LAZY = { conversation = true, commits = true, checks = true }

local FETCH = {
  conversation = function(S, cb)
    api.fetch_conversation(S.target, function(err, node)
      cb(err, node and conversation.normalize(node))
    end)
  end,
  commits = function(S, cb)
    -- The list and the checks state of each commit load side by side; a failed state read only costs the check marks.
    local raw, statuses, failed
    local waiting = 2
    local function done()
      waiting = waiting - 1
      if waiting == 0 and not failed then
        cb(nil, commits.normalize(raw, statuses))
      end
    end
    api.fetch_commits(S.target, function(err, list)
      if err then
        failed = true
        return cb(err)
      end
      raw = list
      done()
    end)
    api.fetch_commit_status(S.target, function(_, map)
      statuses = map
      done()
    end)
  end,
  checks = function(S, cb)
    api.fetch_checks(S.target, function(err, node)
      cb(err, node and checks.normalize(node))
    end)
  end,
}

local function view()
  return require("pr_review.view")
end

local function notify(text, level)
  vim.notify("PR review: " .. text, level or vim.log.levels.INFO)
end

local function valid_buf(buf)
  return buf ~= nil and vim.api.nvim_buf_is_valid(buf)
end

-- Sets the session up to show Files changed with nothing fetched yet; the start view is swapped in after the first draw.
function M.init(S)
  S.page = "files"
  S.data = {}
  S.state = {}
  S.errors = {}
  S.epoch = 0
  S.page_bufs = {}
  S.page_built = {}
  S.memo = {} -- where the cursor was in a view that is not showing, for when it comes back
end

-- The buffer of a view, made on first use with its keys.
local function buffer_of(S, page)
  if page == "files" then
    return S.buf
  elseif page == "commit" then
    return S.commit and S.commit.buf
  end
  local buf = S.page_bufs[page]
  if valid_buf(buf) then
    return buf
  end
  buf = view().scratch("pr-review://" .. S.key .. "/" .. page, "prreview")
  vim.bo[buf].bufhidden = "hide"
  S.page_bufs[page] = buf
  require("pr_review.keymap").apply(S, "main", buf, page)
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = function()
      hints.update_win(S, S.main_win)
    end,
  })
  if page == "conversation" then
    -- Coming back from a compose box: a new width the box held up is laid out now.
    vim.api.nvim_create_autocmd("WinEnter", {
      buffer = buf,
      callback = function()
        vim.schedule(function()
          M.refit(S)
        end)
      end,
    })
  end
  return buf
end

M.buffer_of = buffer_of

local WINDOW = {
  conversation = { wrap = true, linebreak = true, breakindent = true },
}

-- The window options of a view that is not the diff, over the review tab's defaults.
local function window_options(S, page)
  local v = view()
  v.set_win(
    S.main_win,
    vim.tbl_extend(
      "force",
      v.WIN_OPTS,
      { relativenumber = S.relative, foldenable = false },
      WINDOW[page] or {}
    )
  )
end

-- Where the cursor is in a view, as the item it is on and how far into it, so a redraw keeps its place.
local function remember(S, page, buf)
  local built = S.page_built[page]
  if not built or vim.api.nvim_win_get_buf(S.main_win) ~= buf then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(S.main_win)[1]
  local item = built.items[row]
  if not item then
    return { row = row }
  end
  local first = row
  while built.items[first - 1] and built.items[first - 1].key == item.key do
    first = first - 1
  end
  return { key = item.key, offset = row - first, row = row }
end

local function restore(S, page, buf, spot)
  if not spot or vim.api.nvim_win_get_buf(S.main_win) ~= buf then
    return
  end
  local built = S.page_built[page]
  local row = spot.row
  if spot.key then
    for r = 1, #built.lines do
      if built.items[r] and built.items[r].key == spot.key then
        row = r
        while
          built.items[row + 1]
          and built.items[row + 1].key == spot.key
          and row - r < spot.offset
        do
          row = row + 1
        end
        break
      end
    end
  end
  pcall(vim.api.nvim_win_set_cursor, S.main_win, { math.min(row, #built.lines), 0 })
end

-- Draws a view from what is known: its data, or the loading or error text when it has none.
function M.draw(S, page)
  local buf = S.page_bufs[page]
  if not S.pr or not valid_buf(buf) then
    return
  end
  local width = vim.api.nvim_win_is_valid(S.main_win) and vim.api.nvim_win_get_width(S.main_win)
    or 80
  local opts = {
    now = os.time(),
    width = width,
    state = S.errors[page] and "error" or "loading",
    error = S.errors[page],
  }
  local data = S.data[page]
  local built
  if page == "conversation" then
    built = conversation.build(S.pr, data, opts)
  elseif page == "commits" then
    built = commits.build(data, opts)
  else
    built = checks.build(data, opts)
  end
  -- A view that is not showing has no window to ask, and drawing into it moves its saved cursor to the top, so the
  -- place noted when it was left is kept and put back when it is shown again.
  local shown = vim.api.nvim_win_is_valid(S.main_win)
    and vim.api.nvim_win_get_buf(S.main_win) == buf
  local spot = S.memo[page] or (shown and remember(S, page, buf)) or nil
  panel.apply(buf, M.NS.page, built)
  S.page_built[page] = built
  if shown then
    restore(S, page, buf, spot)
    S.memo[page] = nil
  else
    S.memo[page] = spot
  end
end

-- Lays Conversation out again when its window has another width, because its cards are drawn to fit it. A compose box
-- open in it holds this up: a redraw would close the box.
function M.refit(S)
  local built = S.page_built.conversation
  if S.page ~= "conversation" or not built or not vim.api.nvim_win_is_valid(S.main_win) then
    return
  end
  local box = inline_input.current()
  if box and box.abuf == S.page_bufs.conversation then
    return
  end
  if built.width ~= vim.api.nvim_win_get_width(S.main_win) then
    M.draw(S, "conversation")
  end
end

-- Draws the tab strip for the view that is showing.
function M.draw_strip(S)
  if not valid_buf(S.strip_buf) then
    return
  end
  local commit = S.page == "commit" and S.commit and S.commit.current
  local width = S.strip_win
      and vim.api.nvim_win_is_valid(S.strip_win)
      and vim.api.nvim_win_get_width(S.strip_win)
    or nil
  S.strip_built = tabs.build(S.pr, S.page, {
    data = S.data,
    commit = commit and commit.short,
    width = width,
  })
  panel.apply(S.strip_buf, M.NS.strip, S.strip_built)
end

-- Draws the view and fetches its data when it has none, or its data is old. A late answer from before a refresh is
-- dropped.
function M.ensure(S, page)
  M.draw(S, page)
  if S.state[page] == "fresh" or S.state[page] == "loading" then
    return
  end
  S.state[page] = "loading"
  S.errors[page] = nil
  local epoch = S.epoch
  FETCH[page](S, function(err, data)
    if S.epoch ~= epoch or not valid_buf(S.buf) then
      return
    end
    S.state[page] = err and "error" or "fresh"
    S.errors[page] = err
    if data then
      S.data[page] = data
    end
    if err then
      notify(("could not load the %s: %s"):format(page, err), vim.log.levels.ERROR)
    end
    M.draw(S, page)
    M.draw_strip(S)
    hints.update_win(S, S.main_win)
    local waiting = S.waiters and S.waiters[page]
    if waiting then
      S.waiters[page] = nil
      for _, cb in ipairs(waiting) do
        cb(err)
      end
    end
  end)
end

-- Runs `cb(err)` once the view's data is drawn: at once when it already is, else after the fetch under way or the one
-- this starts. An answer from before a refresh is dropped, so a caller waits for the fetch after it.
function M.when_loaded(S, page, cb)
  M.ensure(S, page)
  if S.state[page] == "loading" then
    S.waiters = S.waiters or {}
    S.waiters[page] = S.waiters[page] or {}
    table.insert(S.waiters[page], cb)
  else
    cb(S.errors[page])
  end
end

-- Forgets what was fetched, so the next look fetches again. What was drawn stays until the new data arrives.
function M.invalidate(S)
  S.epoch = S.epoch + 1
  S.state = {}
  S.errors = {}
end

-- Runs after the pull request is drawn: the strip's counts, and the view that is showing, fetched again if it needs it.
function M.after_draw(S)
  M.draw_strip(S)
  if M.LAZY[S.page] then
    M.ensure(S, S.page)
  end
end

-- Puts a view's buffer in the window.
local function swap(S, page)
  local buf = buffer_of(S, page)
  if not valid_buf(buf) or not vim.api.nvim_win_is_valid(S.main_win) then
    return false
  end
  local from = S.page
  if M.LAZY[from] and valid_buf(S.page_bufs[from]) then
    S.memo[from] = remember(S, from, S.page_bufs[from])
  end
  S.page = page
  vim.api.nvim_win_set_buf(S.main_win, buf)
  local v = view()
  if page == "files" or page == "commit" then
    v.set_win(S.main_win, { relativenumber = S.relative })
    v.sync_folds(S)
    v.follow(S)
  else
    window_options(S, page)
  end
  M.draw_strip(S)
  if M.LAZY[page] then
    M.ensure(S, page)
  end
  hints.update(S)
  return true
end

M.swap = swap

-- Shows a view. From the file panel the focus moves to the view, so its keys are at hand.
function M.show(S, page)
  if not S.pr then
    return notify("the pull request is still loading")
  end
  if page ~= S.page and swap(S, page) then
    if vim.api.nvim_get_current_win() == S.panel_win then
      vim.api.nvim_set_current_win(S.main_win)
    end
  end
end

-- The view `delta` tabs along, wrapping around.
function M.step(S, delta)
  M.show(S, tabs.step(S.page, delta))
end

-- `<cr>` on an item of a view: an issue reference opens on the issue screen, a thread opens in the diff, a commit's diff
-- opens, anything else opens its page.
function M.open_item(S, ctx)
  if ctx.issue then
    return require("pr_review.issue_screen").open_ref(ctx.issue)
  elseif ctx.kind == "thread" then
    return view().jump(S, ctx)
  elseif ctx.kind == "merge_action" and ctx.action then
    return require("pr_review.pr_actions").act(S, ctx.action)
  elseif ctx.kind == "commit" and ctx.commit then
    return require("pr_review.commit_diff").open(S, ctx.commit)
  elseif ctx.url then
    return vim.ui.open(ctx.url)
  end
  notify("nothing to open here", vim.log.levels.WARN)
end

-- Back from a commit's diff to the whole pull request.
function M.back(S)
  if S.page == "commit" then
    M.show(S, "files")
  end
end

-- The full message of a commit in a floating window.
function M.show_message(S, ctx)
  local commit = ctx.commit
  if not commit then
    return notify("no commit here", vim.log.levels.WARN)
  end
  local lines = commits.message_lines(commit)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "gitcommit"
  local width = 40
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
    title = (" commit %s "):format(commit.short),
    title_pos = "center",
    footer = " q or <esc> closes ",
    footer_pos = "center",
  })
  vim.wo[win].wrap = true
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  for _, lhs in ipairs({ "q", "<esc>" }) do
    vim.keymap.set("n", lhs, close, {
      buffer = buf,
      nowait = true,
      desc = "PR review: close the commit message",
    })
  end
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = close })
  return buf, win
end

-- A click on the tab strip: switches to the view under the pointer.
function M.click(S)
  local pos = vim.fn.getmousepos()
  if pos.winid ~= S.strip_win or not S.strip_built then
    return
  end
  local page = tabs.page_at(S.strip_built, pos.wincol - 1)
  if page then
    M.show(S, page)
  end
end

return M
