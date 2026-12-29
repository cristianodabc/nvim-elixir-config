-- The issue screen: a repository's issues in their own tab page, so an issue is read and managed without the browser.
-- One tab per repository with one window and two pages, each its own scratch buffer swapped into the window: the list
-- (pr_review.issue_list) and one issue (pr_review.issue_view). `<cr>` on a list row opens the issue, `<bs>` goes back
-- to the list. Opening a reference (`:Issues 12`, a #12 in a pull request's Conversation or on an issue) reads it first,
-- so a number that is a pull request opens in the review tab instead, and a failure leaves no empty tab behind.
--
-- Changing the issue is pr_review.issue_actions' business; after it the issue is read again and the list is marked
-- stale, so it is read again when it is shown. The keys come from pr_review.issue_keymap, the hint line in the winbar
-- from the same table.
local hints = require("pr_review.hints")
local issue_api = require("pr_review.issue_api")
local issue_keymap = require("pr_review.issue_keymap")
local issue_list = require("pr_review.issue_list")
local issue_ref = require("pr_review.issue_ref")
local issue_view = require("pr_review.issue_view")
local panel = require("pr_review.panel")
local view = require("pr_review.view")

local M = {}

M.sessions = {}
M.NS = vim.api.nvim_create_namespace("pr_review.issues")
-- The clock; checks pin it.
M.now = os.time

local function notify(text, level, opts)
  vim.notify("Issues: " .. text, level or vim.log.levels.INFO, opts)
end

local function valid_buf(buf)
  return buf ~= nil and vim.api.nvim_buf_is_valid(buf)
end

local function list_url(S)
  return ("https://github.com/%s/%s/issues"):format(S.repo.owner, S.repo.name)
end

-- The session whose tab is current, or nil.
function M.current()
  local tab = vim.api.nvim_get_current_tabpage()
  for _, S in pairs(M.sessions) do
    if S.tab == tab then
      return S
    end
  end
end

local function width(S)
  return view.valid_win(S.win) and vim.api.nvim_win_get_width(S.win) or 80
end

-- The item key under the cursor of a page, so a redraw keeps its place.
local function spot(S, page)
  local built = S[page].built
  if not built or not view.valid_win(S.win) or vim.api.nvim_win_get_buf(S.win) ~= S[page].buf then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(S.win)[1]
  return { row = row, key = built.items[row] and built.items[row].key }
end

local function restore(S, page, at)
  if not at or vim.api.nvim_win_get_buf(S.win) ~= S[page].buf then
    return
  end
  local built = S[page].built
  local row = at.row
  if at.key then
    for r = 1, #built.lines do
      if built.items[r] and built.items[r].key == at.key then
        row = r
        break
      end
    end
  end
  pcall(vim.api.nvim_win_set_cursor, S.win, { math.max(math.min(row, #built.lines), 1), 0 })
end

-- What is under the cursor of the screen's window: see pr_review.issue_keymap for the fields.
function M.context_at(S, row, col)
  local page = S.page
  local built = S[page].built
  local item = built and built.items[row]
  local ctx =
    { page = page, row = row, col = col or 0, kind = item and item.kind or "none", item = item }
  if page == "list" then
    ctx.url = list_url(S)
    if item and item.kind == "issue" then
      ctx.number, ctx.url = item.number, item.url
    end
    return ctx
  end
  local data = S.issue.data
  ctx.number = S.issue.number
  ctx.state = data and data.state
  ctx.url = data and data.url
  if item and item.kind == "comment" then
    ctx.comment, ctx.url = item.comment, item.comment.url or ctx.url
  end
  local line = valid_buf(S.issue.buf)
    and vim.api.nvim_buf_get_lines(S.issue.buf, row - 1, row, false)[1]
  local ref = line and issue_ref.at(line, ctx.col, S.repo, item and item.kind == "event")
  if
    ref
    and not (ref.owner == S.repo.owner and ref.name == S.repo.name and ref.number == ctx.number)
  then
    ctx.ref = ref
  end
  return ctx
end

-- The context at the cursor of the current window when it is the screen's, else nil.
function M.context(S)
  if vim.api.nvim_get_current_win() ~= S.win then
    return nil
  end
  local cursor = vim.api.nvim_win_get_cursor(S.win)
  return M.context_at(S, cursor[1], cursor[2])
end

-- Draws the hint line of the window from its cursor.
function M.update_hint(S)
  if not view.valid_win(S.win) then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(S.win)
  local ctx = M.context_at(S, cursor[1], cursor[2])
  S.hint = issue_keymap.hint_items(ctx)
  vim.api.nvim_set_option_value(
    "winbar",
    hints.bar(S.hint, width(S)),
    { win = S.win, scope = "local" }
  )
end

function M.draw_list(S)
  if not valid_buf(S.list.buf) then
    return
  end
  local at = spot(S, "list")
  S.list.built = issue_list.build({
    repo = S.repo,
    filters = S.list.filters,
    data = S.list.data,
    state = S.list.state,
    error = S.list.error,
  }, { now = M.now(), width = width(S) })
  panel.apply(S.list.buf, M.NS, S.list.built)
  restore(S, "list", at)
  M.update_hint(S)
end

function M.draw_issue(S)
  if not valid_buf(S.issue.buf) then
    return
  end
  local at = spot(S, "issue")
  local data = S.issue.data
  if data then
    S.issue.built =
      issue_view.build(data, { now = M.now(), width = width(S), error = S.issue.failed })
  else
    local w = require("pr_review.conversation").writer()
    if S.issue.state == "error" then
      w.add(
        (" Could not load #%d: %s"):format(S.issue.number, tostring(S.issue.error)),
        "PRReviewFail"
      )
      w.add(" Press R to try again, or <bs> for the list.", "PRReviewMeta")
    else
      w.add((" Loading #%d ..."):format(S.issue.number), "PRReviewMeta")
    end
    S.issue.built = { lines = w.lines, marks = w.marks, items = w.items }
  end
  panel.apply(S.issue.buf, M.NS, S.issue.built)
  restore(S, "issue", at)
  M.update_hint(S)
end

-- Reads the list again with the filters. A late answer from before a newer read is dropped.
function M.load_list(S)
  S.list.epoch = S.list.epoch + 1
  local epoch = S.list.epoch
  S.list.state, S.list.error, S.list.stale = "loading", nil, nil
  M.draw_list(S)
  issue_api.fetch_list(S.repo, S.list.filters, function(err, data)
    if S.list.epoch ~= epoch or M.sessions[S.key] ~= S then
      return
    end
    if err then
      S.list.state, S.list.error = "error", err
      notify("could not load the issues: " .. err, vim.log.levels.ERROR)
    else
      S.list.state, S.list.data = "ready", data
    end
    M.draw_list(S)
  end)
end

-- Keeps an issue node as the page's data.
local function take(S, node)
  local data = issue_view.normalize(node)
  data.repo = S.key
  S.issue.data, S.issue.state, S.issue.error = data, "ready", nil
end

-- Reads the issue again. A number that turned out to be a pull request opens in the review tab.
function M.load_issue(S)
  S.issue.epoch = S.issue.epoch + 1
  local epoch, number = S.issue.epoch, S.issue.number
  S.issue.state = "loading"
  if not S.issue.data then
    M.draw_issue(S)
  end
  issue_api.fetch_issue(
    { owner = S.repo.owner, name = S.repo.name, number = number },
    function(err, node)
      if S.issue.epoch ~= epoch or M.sessions[S.key] ~= S then
        return
      end
      if err then
        S.issue.state, S.issue.error = "error", err
        notify(("could not load #%d: %s"):format(number, err), vim.log.levels.ERROR)
      elseif node.__typename ~= "Issue" then
        S.issue.state = "ready"
        return require("pr_review").open(("%s#%d"):format(S.key, number))
      else
        take(S, node)
      end
      M.draw_issue(S)
    end
  )
end

local WINDOW = {
  list = { wrap = false },
  issue = { wrap = true, linebreak = true, breakindent = true },
}

local function swap(S, page)
  S.page = page
  vim.api.nvim_win_set_buf(S.win, S[page].buf)
  view.set_win(
    S.win,
    vim.tbl_extend("force", view.WIN_OPTS, {
      relativenumber = require("pr_review.config").options.relative_numbers,
      foldenable = false,
    }, WINDOW[page])
  )
end

-- Shows the list, read again when it was never read or an action made it stale.
function M.show_list(S)
  swap(S, "list")
  if not S.list.state or S.list.stale then
    return M.load_list(S)
  end
  M.draw_list(S)
end

-- Shows issue `number`, drawn from `node` when the caller has just read it, else read now.
function M.show_issue(S, number, node)
  local same = S.issue.number == number
  S.issue.number = number
  if not same then
    S.issue.data, S.issue.built, S.issue.failed = nil, nil, nil
  end
  swap(S, "issue")
  if node then
    S.issue.epoch = S.issue.epoch + 1
    take(S, node)
    M.draw_issue(S)
    pcall(vim.api.nvim_win_set_cursor, S.win, { 1, 0 })
    return
  end
  M.load_issue(S)
end

-- Deletes the screen's buffers.
local function wipe(S)
  pcall(vim.api.nvim_del_augroup_by_name, "PRReviewIssues:" .. S.key)
  for _, buf in ipairs({ S.list.buf, S.issue.buf }) do
    if valid_buf(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

function M.close(S)
  M.sessions[S.key] = nil
  require("pr_review.inline_input").dismiss("the issue tab closed", S.win)
  if vim.api.nvim_tabpage_is_valid(S.tab) then
    if #vim.api.nvim_list_tabpages() == 1 then
      vim.cmd("tabnew")
    end
    vim.cmd(("tabclose %d"):format(vim.api.nvim_tabpage_get_number(S.tab)))
  end
  wipe(S)
  if S.prev_tab and vim.api.nvim_tabpage_is_valid(S.prev_tab) then
    vim.api.nvim_set_current_tabpage(S.prev_tab)
  end
end

local function buffer(S, page)
  local buf = view.scratch(
    ("pr-review://issues/%s%s"):format(S.key, page == "issue" and "/issue" or ""),
    "prreview"
  )
  vim.bo[buf].bufhidden = "hide"
  issue_keymap.apply(S, buf, page)
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = S.group,
    buffer = buf,
    callback = function()
      M.update_hint(S)
    end,
  })
  return buf
end

-- The tab of a repository: switched to when it is open, else made.
local function session(repo)
  local key = repo.owner .. "/" .. repo.name
  local S = M.sessions[key]
  if S and vim.api.nvim_tabpage_is_valid(S.tab) then
    vim.api.nvim_set_current_tabpage(S.tab)
    return S
  end
  S = {
    key = key,
    repo = { owner = repo.owner, name = repo.name },
    prev_tab = vim.api.nvim_get_current_tabpage(),
    page = "list",
    list = { filters = vim.deepcopy(issue_list.DEFAULT_FILTERS), epoch = 0 },
    issue = { epoch = 0 },
  }
  M.sessions[key] = S
  S.group = vim.api.nvim_create_augroup("PRReviewIssues:" .. key, { clear = true })
  vim.cmd("tabnew")
  S.tab = vim.api.nvim_get_current_tabpage()
  S.win = vim.api.nvim_get_current_win()
  local placeholder = vim.api.nvim_get_current_buf()
  S.list.buf = buffer(S, "list")
  S.issue.buf = buffer(S, "issue")
  vim.api.nvim_win_set_buf(S.win, S.list.buf)
  if valid_buf(placeholder) and placeholder ~= S.list.buf then
    pcall(vim.api.nvim_buf_delete, placeholder, { force = true })
  end
  vim.api.nvim_create_autocmd("WinResized", {
    group = S.group,
    callback = function()
      if M.sessions[key] == S and view.valid_win(S.win) then
        if S.page == "list" then
          M.draw_list(S)
        else
          M.draw_issue(S)
        end
      end
    end,
  })
  -- Closing the tab by any route takes its buffers with it.
  vim.api.nvim_create_autocmd("WinClosed", {
    group = S.group,
    pattern = tostring(S.win),
    once = true,
    callback = function()
      vim.schedule(function()
        if M.sessions[key] == S then
          M.sessions[key] = nil
        end
        wipe(S)
      end)
    end,
  })
  return S
end

-- The list of a repository ({ owner, name }), or of the current directory's when `repo` is nil.
function M.open_list(repo)
  if not repo then
    return issue_api.current_repo(function(err, found)
      if err then
        return notify(err, vim.log.levels.ERROR)
      end
      M.open_list(found)
    end)
  end
  M.show_list(session(repo))
end

-- Opens a reference ({ owner, name, number }): an issue on the issue screen, a pull request in the review tab. It is
-- read first, so nothing opens when it cannot be read. `cb(err)` runs once it is drawn.
function M.open_ref(ref, cb)
  notify(("loading %s…"):format(issue_ref.text(ref)))
  issue_api.fetch_issue(ref, function(err, node)
    if err then
      notify(("could not open %s: %s"):format(issue_ref.text(ref), err), vim.log.levels.ERROR)
      return cb and cb(err)
    end
    if node.__typename ~= "Issue" then
      return require("pr_review").open(issue_ref.text(ref), cb)
    end
    M.show_issue(session(ref), ref.number, node)
    if cb then
      cb(nil)
    end
  end)
end

-- What `:Issues` takes: "" for the list of the current directory's repository, or a number, `#12`, `owner/name#12` or
-- an issue URL for one issue. `cb(err)` runs once it is drawn.
function M.open(arg, cb)
  arg = vim.trim(arg or "")
  if arg == "" then
    return M.open_list()
  end
  local ref = issue_ref.all(arg)[1]
  if ref and ref.from == 1 and ref.to == #arg then
    return M.open_ref(ref, cb)
  end
  local number = arg:match("^#?(%d+)$")
  if not number then
    local err = "Issues takes an issue number, owner/name#N or an issue URL, not " .. arg
    notify(err, vim.log.levels.ERROR)
    return cb and cb(err)
  end
  issue_api.current_repo(function(err, repo)
    if err then
      notify(err, vim.log.levels.ERROR)
      return cb and cb(err)
    end
    M.open_ref({ owner = repo.owner, name = repo.name, number = tonumber(number) }, cb)
  end)
end

-- `<cr>`: an issue of the list, the state or filter row, a reference on the issue page, or a row of its action box.
function M.open_item(S, ctx)
  if ctx.page == "list" then
    if ctx.kind == "issue" then
      return M.show_issue(S, ctx.number)
    elseif ctx.kind == "state" then
      return M.filter(S, "state")
    elseif ctx.kind == "filters" then
      return M.filter(S, "menu")
    end
  elseif ctx.ref then
    return M.open_ref(ctx.ref)
  elseif ctx.kind == "issue_action" then
    local actions = require("pr_review.issue_actions")
    if ctx.item.action == "menu" then
      return actions.menu(S)
    elseif ctx.item.action == "comment" then
      return actions.act(S, "comment")
    end
    return actions.close_or_reopen(S)
  end
  notify("nothing to open here", vim.log.levels.WARN)
end

function M.refresh(S)
  if S.page == "list" then
    return M.load_list(S)
  end
  M.load_issue(S)
end

-- After an action: the outcome stays on the page when it failed, the issue is read again and the list goes stale.
function M.after_change(S, err)
  S.issue.failed = err
  S.list.stale = true
  M.load_issue(S)
end

function M.browse(S, ctx)
  vim.ui.open(ctx.url or list_url(S))
end

-- Copies the issue's own URL (on the list, the issue under the cursor) to the clipboard and the unnamed register.
function M.copy_link(S, ctx)
  local url = ctx.page == "issue" and S.issue.data and S.issue.data.url
    or ctx.page == "list" and ctx.number and ctx.url
  if not url then
    return notify(
      ctx.page == "issue" and "the issue is still loading" or "no issue here to copy",
      vim.log.levels.WARN
    )
  end
  vim.fn.setreg('"', url)
  pcall(vim.fn.setreg, "+", url)
  notify("copied " .. url)
end

M.FILTER_MENU = {
  { kind = "state", label = "State: open, closed or all…" },
  { kind = "label", label = "Label…" },
  { kind = "assignee", label = "Assignee…" },
  { kind = "author", label = "Author…" },
  { kind = "text", label = "Search…" },
  { kind = "clear", label = "Clear the filters" },
}

M.ANY_LABEL = "Any label"
M.ANYONE = "Anyone"
M.NOBODY = "Nobody (no assignee)"
M.ME = "You (@me)"

local function apply_filter(S, field, value)
  if S.list.filters[field] == value then
    return
  end
  S.list.filters[field] = value
  S.list.data = nil
  M.load_list(S)
end

local function pick(items, prompt, cb)
  vim.ui.select(items, {
    prompt = prompt,
    format_item = function(item)
      return type(item) == "table" and item.label or item
    end,
  }, function(item)
    if item ~= nil then
      cb(item)
    end
  end)
end

local FILTERS = {}

function FILTERS.state(S)
  pick(issue_list.STATES, "Show which issues?", function(item)
    apply_filter(S, "state", item.id)
  end)
end

function FILTERS.label(S)
  require("pr_review.pr_api").fetch_labels(S.repo, function(err, names)
    if err then
      return notify("could not list the labels: " .. err, vim.log.levels.ERROR)
    end
    local items = { M.ANY_LABEL }
    vim.list_extend(items, names)
    pick(items, "Show issues with the label", function(item)
      apply_filter(S, "label", item ~= M.ANY_LABEL and item or nil)
    end)
  end)
end

function FILTERS.assignee(S)
  require("pr_review.pr_api").fetch_assignable(S.repo, function(err, logins)
    if err then
      return notify("could not list who can be assigned: " .. err, vim.log.levels.ERROR)
    end
    local items = { M.ANYONE, M.NOBODY, M.ME }
    vim.list_extend(items, logins)
    pick(items, "Show issues assigned to", function(item)
      local value = item
      if item == M.ANYONE then
        value = nil
      elseif item == M.NOBODY then
        value = "none"
      elseif item == M.ME then
        value = "@me"
      end
      apply_filter(S, "assignee", value)
    end)
  end)
end

local function ask(S, field, prompt)
  vim.ui.input({ prompt = prompt, default = S.list.filters[field] or "" }, function(text)
    if text == nil then
      return
    end
    text = vim.trim(text)
    apply_filter(S, field, text ~= "" and text or nil)
  end)
end

function FILTERS.author(S)
  ask(S, "author", "Show issues opened by (a login, empty for anyone): ")
end

function FILTERS.text(S)
  ask(S, "text", "Search the issues for (empty for no search): ")
end

function FILTERS.clear(S)
  local f = S.list.filters
  if not (f.label or f.assignee or f.author or f.text) then
    return notify("no filter to clear")
  end
  f.label, f.assignee, f.author, f.text = nil, nil, nil, nil
  S.list.data = nil
  M.load_list(S)
end

function FILTERS.menu(S)
  pick(M.FILTER_MENU, "Change which filter?", function(item)
    FILTERS[item.kind](S)
  end)
end

-- Changes one filter of the list (`kind` is state, label, assignee, author, text, clear or menu) and reads it again.
function M.filter(S, kind)
  FILTERS[kind](S)
end

return M
