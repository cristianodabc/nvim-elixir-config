-- The Linear tab: one window and two pages, each its own scratch buffer swapped into the window: the issue list
-- (linear.list_view) and one issue (linear.issue_view). `<cr>` opens an issue, from the list or from another issue, and
-- `q` or `<bs>` goes back the way it came. Everything is read from Linear when it is opened and on `refresh`; going back
-- shows what was read before. The keys come from linear.keymap, the hint line in the winbar from the same table.
local api = require("linear.api")
local filters = require("linear.filters")
local hints = require("pr_review.hints")
local issue_view = require("linear.issue_view")
local keymap = require("linear.keymap")
local list_view = require("linear.list_view")
local panel = require("pr_review.panel")
local ref = require("linear.ref")
local view = require("pr_review.view")

local M = {}

M.NS = vim.api.nvim_create_namespace("linear")
-- The clock; checks pin it.
M.now = os.time
-- The one session, or nil: { tab, win, page, list, issue, stack }. `stack` holds the issues to go back to.
M.session = nil

local function notify(text, level)
  vim.notify("Linear: " .. text:gsub("^Linear: ", ""), level or vim.log.levels.INFO)
end

local function failed(text)
  notify(text, vim.log.levels.ERROR)
end

local function valid_buf(buf)
  return buf ~= nil and vim.api.nvim_buf_is_valid(buf)
end

-- Whether the window shows the buffer of `page`.
local function shows(S, page)
  return view.valid_win(S.win) and vim.api.nvim_win_get_buf(S.win) == S[page].buf
end

-- The columns the text has, without the number column.
local function width(S)
  if not view.valid_win(S.win) then
    return 100
  end
  return vim.api.nvim_win_get_width(S.win) - vim.fn.getwininfo(S.win)[1].textoff
end

-- The first row of the item at `row`, whose rows all share its key.
local function top_of(built, row)
  local key = built.items[row] and built.items[row].key
  while key and row > 1 and built.items[row - 1] and built.items[row - 1].key == key do
    row = row - 1
  end
  return row, key
end

-- Where the cursor is on a page, as the item under it and the rows into that item, so a redraw keeps its place.
local function spot(S, page)
  local built = S[page].built
  if not built or not shows(S, page) then
    return nil
  end
  local cursor = vim.api.nvim_win_get_cursor(S.win)
  local top, key = top_of(built, cursor[1])
  return { row = cursor[1], col = cursor[2], key = key, offset = cursor[1] - top }
end

local function restore(S, page, at)
  if not at or not shows(S, page) then
    return
  end
  local built = S[page].built
  local row = at.row
  for r = 1, at.key and #built.lines or 0 do
    if built.items[r] and built.items[r].key == at.key then
      local target = r + at.offset
      row = built.items[target] and built.items[target].key == at.key and target or r
      break
    end
  end
  pcall(
    vim.api.nvim_win_set_cursor,
    S.win,
    { math.max(math.min(row, #built.lines), 1), at.col or 0 }
  )
end

-- What is under the cursor of the window: see linear.keymap for the fields.
function M.context(S)
  if not shows(S, S.page) then
    return nil
  end
  local cursor = vim.api.nvim_win_get_cursor(S.win)
  local built = S[S.page].built
  local item = built and built.items[cursor[1]]
  local ctx = {
    page = S.page,
    kind = item and item.kind or "none",
    item = item,
    identifier = item and item.identifier,
    url = item and item.url,
  }
  if S.page == "list" then
    ctx.issue_url = ctx.url
    return ctx
  end
  local data = S.issue.data
  ctx.issue_url = data and data.url
  ctx.url = ctx.url or ctx.issue_url
  if not ctx.identifier then
    local found =
      ref.at(vim.api.nvim_buf_get_lines(S.issue.buf, cursor[1] - 1, cursor[1], false)[1], cursor[2])
    ctx.identifier = found ~= S.issue.id and found or nil
  end
  return ctx
end

-- Draws the hint line of the window from its cursor.
function M.update_hint(S)
  local ctx = M.context(S)
  if ctx then
    S.hint = keymap.hint_items(ctx)
    vim.api.nvim_set_option_value(
      "winbar",
      hints.bar(S.hint, vim.api.nvim_win_get_width(S.win)),
      { win = S.win, scope = "local" }
    )
  end
end

local function draw(S, page, built, at)
  S[page].built = built
  panel.apply(S[page].buf, M.NS, built)
  restore(S, page, at)
  M.update_hint(S)
end

function M.draw_list(S)
  if not valid_buf(S.list.buf) then
    return
  end
  local at = spot(S, "list")
  local fresh = S.list.data and not S.list.placed
  local built = list_view.build(S.list, { now = M.now(), width = width(S) })
  if fresh then
    -- The first rows of a new list: the cursor goes to the first issue.
    S.list.placed = true
    at = built.first and { row = built.first } or at
  end
  draw(S, "list", built, at)
end

function M.draw_issue(S)
  if not valid_buf(S.issue.buf) then
    return
  end
  local issue = S.issue
  if issue.data then
    local opts = { now = M.now(), width = width(S), error = issue.error }
    return draw(S, "issue", issue_view.build(issue.data, opts), spot(S, "issue"))
  end
  local w = require("pr_review.conversation").writer()
  if issue.error then
    w.add((" Could not load %s: %s"):format(issue.id, issue.error), "PRReviewFail")
    w.add(" Press r to try again, or q to go back.", "PRReviewMeta")
  else
    w.add((" Loading %s ..."):format(issue.id), "PRReviewMeta")
  end
  draw(S, "issue", { lines = w.lines, marks = w.marks, items = w.items })
end

local function redraw(S)
  if S.page == "list" then
    M.draw_list(S)
  else
    M.draw_issue(S)
  end
end

-- Reads the list again. An answer older than the last read is dropped. The rows read before stay until the new ones
-- come, and stay with the error when they do not. `announce` says how it went, for a refresh.
function M.load_list(S, announce)
  local list = S.list
  list.epoch = list.epoch + 1
  local epoch = list.epoch
  list.state, list.error = "loading", nil
  M.draw_list(S)
  api.fetch_list(list.view, list.filters, function(err, data)
    if list.epoch ~= epoch or M.session ~= S then
      return
    end
    if err then
      list.state, list.error = "error", err
      failed(err)
    else
      list.state, list.data = "ready", data
      if announce then
        notify(("refreshed, %d issue%s"):format(#data.issues, #data.issues == 1 and "" or "s"))
      end
    end
    M.draw_list(S)
  end)
end

-- Reads the issue of the page again, like `load_list`.
function M.load_issue(S, announce)
  local issue = S.issue
  issue.epoch = issue.epoch + 1
  local epoch = issue.epoch
  issue.error = nil
  if not issue.data then
    M.draw_issue(S)
  end
  api.fetch_issue(issue.id, function(err, node)
    if issue.epoch ~= epoch or M.session ~= S then
      return
    end
    if err then
      issue.error = err
      failed(err)
    else
      issue.data = issue_view.normalize(node)
      if announce then
        notify("refreshed " .. issue.data.identifier)
      end
    end
    M.draw_issue(S)
  end)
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

local function show_list(S)
  swap(S, "list")
  if not S.list.state then
    return M.load_list(S)
  end
  M.draw_list(S)
end

-- Opens an issue by identifier. From another issue, that one is kept to go back to.
function M.show_issue(S, identifier)
  local issue = S.issue
  if S.page == "issue" then
    if issue.id == identifier then
      return M.load_issue(S)
    end
    table.insert(S.stack, { id = issue.id, data = issue.data, at = spot(S, "issue") })
  end
  issue.id, issue.data, issue.built = identifier, nil, nil
  swap(S, "issue")
  M.load_issue(S)
  pcall(vim.api.nvim_win_set_cursor, S.win, { 1, 0 })
end

-- Goes back to the issue this one was opened from, else to the list; from the list, closes the tab.
function M.back(S)
  if S.page == "list" then
    return M.close(S)
  end
  local issue = S.issue
  -- A late answer for the issue being left must not land on the one shown next.
  issue.epoch = issue.epoch + 1
  local last = table.remove(S.stack)
  if not last then
    return show_list(S)
  end
  issue.id, issue.data, issue.error, issue.built = last.id, last.data, nil, nil
  if not last.data then
    return M.load_issue(S)
  end
  M.draw_issue(S)
  restore(S, "issue", last.at)
  M.update_hint(S)
end

local function wipe(S)
  pcall(vim.api.nvim_del_augroup_by_id, S.group)
  for _, buf in ipairs({ S.list.buf, S.issue.buf }) do
    if valid_buf(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

function M.close(S)
  M.session = nil
  if vim.api.nvim_tabpage_is_valid(S.tab) then
    if #vim.api.nvim_list_tabpages() == 1 then
      vim.cmd("tabnew")
    end
    vim.cmd(("tabclose %d"):format(vim.api.nvim_tabpage_get_number(S.tab)))
  end
  wipe(S)
  if vim.api.nvim_tabpage_is_valid(S.prev_tab) then
    vim.api.nvim_set_current_tabpage(S.prev_tab)
  end
end

local function buffer(S, page)
  local buf = view.scratch("linear://" .. page, "linear")
  vim.bo[buf].bufhidden = "hide"
  keymap.apply(S, buf, page)
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = S.group,
    buffer = buf,
    callback = function()
      M.update_hint(S)
    end,
  })
  return buf
end

-- The Linear tab: switched to when it is open, else made, with the saved view and filters.
local function open_tab()
  local S = M.session
  if S and view.valid_win(S.win) then
    vim.api.nvim_set_current_tabpage(S.tab)
    vim.api.nvim_set_current_win(S.win)
    return S
  end
  local saved_view, saved_filters = filters.load()
  S = {
    prev_tab = vim.api.nvim_get_current_tabpage(),
    page = "list",
    list = { view = saved_view, filters = saved_filters, epoch = 0 },
    issue = { epoch = 0 },
    stack = {},
    group = vim.api.nvim_create_augroup("LinearScreen", { clear = true }),
  }
  M.session = S
  vim.cmd("tabnew")
  S.tab = vim.api.nvim_get_current_tabpage()
  S.win = vim.api.nvim_get_current_win()
  local placeholder = vim.api.nvim_get_current_buf()
  S.list.buf, S.issue.buf = buffer(S, "list"), buffer(S, "issue")
  swap(S, "list")
  if valid_buf(placeholder) then
    pcall(vim.api.nvim_buf_delete, placeholder, { force = true })
  end
  vim.api.nvim_create_autocmd("WinResized", {
    group = S.group,
    callback = function()
      if M.session == S and view.valid_win(S.win) then
        redraw(S)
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
        if M.session == S then
          M.session = nil
          wipe(S)
        end
      end)
    end,
  })
  return S
end

-- The list, read again even when it is open.
function M.open_list()
  local S = open_tab()
  S.stack = {}
  S.issue.epoch = S.issue.epoch + 1
  swap(S, "list")
  M.load_list(S)
end

-- What `:Linear` takes: "" for the list, or one issue as ABC-123 or its link.
function M.open(arg)
  if vim.trim(arg or "") == "" then
    return M.open_list()
  end
  local identifier = ref.parse(arg)
  if not identifier then
    return failed("give an issue as ABC-123 or its Linear link, not " .. vim.trim(arg))
  end
  M.show_issue(open_tab(), identifier)
end

function M.refresh(S)
  S = S or M.session
  if not S then
    return notify("nothing is open to refresh; :Linear opens the issues", vim.log.levels.WARN)
  end
  if S.page == "list" then
    return M.load_list(S, true)
  end
  M.load_issue(S, true)
end

-- `<cr>`: an issue, the view row or the filter row.
function M.open_item(S, ctx)
  if ctx.identifier then
    return M.show_issue(S, ctx.identifier)
  elseif ctx.kind == "view" then
    return M.choose_view(S, "menu")
  elseif ctx.kind == "filters" then
    return M.filter(S, "menu")
  end
  notify("nothing to open here", vim.log.levels.WARN)
end

function M.browse(ctx)
  if not ctx.url then
    return notify("no issue here to open", vim.log.levels.WARN)
  end
  vim.ui.open(ctx.url)
end

-- Copies the issue's link to the clipboard and the unnamed register.
function M.copy_link(ctx)
  if not ctx.issue_url then
    return notify("no issue here to copy", vim.log.levels.WARN)
  end
  vim.fn.setreg('"', ctx.issue_url)
  pcall(vim.fn.setreg, "+", ctx.issue_url)
  notify("copied " .. ctx.issue_url)
end

-- Reads the list for a changed view or filter, and saves the choice.
local function changed(S)
  S.list.data, S.list.placed = nil, nil
  filters.save(S.list.view, S.list.filters)
  M.load_list(S)
end

local function pick(items, prompt, cb)
  vim.ui.select(items, {
    prompt = prompt,
    format_item = function(item)
      return item.label
    end,
  }, function(item)
    if item then
      cb(item)
    end
  end)
end

-- Picks from what `fetch(cb)` reads, each node turned into an item by `item_of`, after the `fixed` ones.
local function pick_fetched(S, fetch, prompt, fixed, item_of, cb)
  fetch(function(err, nodes)
    if M.session ~= S then
      return
    end
    if err then
      return failed(err)
    end
    local items = vim.list_slice(fixed)
    for _, node in ipairs(nodes) do
      items[#items + 1] = item_of(node)
    end
    pick(items, prompt, cb)
  end)
end

local function set_view(S, new)
  if not vim.deep_equal(S.list.view, new) then
    S.list.view = new
    changed(S)
  end
end

local VIEWS = {}

function VIEWS.mine(S)
  set_view(S, { kind = "mine" })
end

function VIEWS.team(S)
  pick_fetched(S, api.fetch_teams, "Show the issues of which team?", {}, function(team)
    return { label = ("%s (%s)"):format(team.name, team.key), id = team.id, name = team.name }
  end, function(item)
    set_view(S, { kind = "team", id = item.id, name = item.name })
  end)
end

function VIEWS.project(S)
  pick_fetched(S, api.fetch_projects, "Show the issues of which project?", {}, function(project)
    return { label = project.name, id = project.id, name = project.name }
  end, function(item)
    set_view(S, { kind = "project", id = item.id, name = item.name })
  end)
end

function VIEWS.search(S)
  local current = S.list.view.term or ""
  vim.ui.input({ prompt = "Search every issue for: ", default = current }, function(text)
    text = vim.trim(text or "")
    if text ~= "" and M.session == S then
      set_view(S, { kind = "search", term = text })
    end
  end)
end

function VIEWS.menu(S)
  pick(
    {
      { kind = "mine", label = "My issues" },
      { kind = "team", label = "A team's issues…" },
      { kind = "project", label = "A project's issues…" },
      { kind = "search", label = "Search every issue…" },
    },
    "Show which issues?",
    function(item)
      VIEWS[item.kind](S)
    end
  )
end

-- Switches the list: `kind` is mine, team, project, search or menu.
function M.choose_view(S, kind)
  VIEWS[kind](S)
end

local function set_filter(S, field, value)
  if not vim.deep_equal(S.list.filters[field], value) then
    S.list.filters[field] = value
    changed(S)
  end
end

local FILTERS = {}

function FILTERS.status(S)
  api.fetch_statuses(S.list.view, function(err, states)
    if M.session ~= S then
      return
    end
    if err then
      return failed(err)
    end
    table.sort(states, require("linear.marks").status_before)
    local items, seen = { { label = "Any status" } }, {}
    for _, state in ipairs(states) do
      local key = state.type .. "\0" .. state.name
      if not seen[key] then
        seen[key] = true
        items[#items + 1] = { label = state.name, value = { name = state.name, type = state.type } }
      end
    end
    pick(items, "Show issues with the status", function(item)
      set_filter(S, "status", item.value)
    end)
  end)
end

function FILTERS.assignee(S)
  if S.list.view.kind == "mine" then
    return notify("these are your issues; g2 shows a team's", vim.log.levels.WARN)
  end
  pick_fetched(S, api.fetch_users, "Show issues assigned to", {
    { label = "Anyone" },
    { label = "You", value = { id = filters.ME, name = "you" } },
    { label = "Nobody", value = { id = filters.NOBODY, name = "nobody" } },
  }, function(user)
    local name = list_view.person(user)
    return { label = name, value = { id = user.id, name = name } }
  end, function(item)
    set_filter(S, "assignee", item.value)
  end)
end

function FILTERS.label(S)
  pick_fetched(
    S,
    api.fetch_labels,
    "Show issues with the label",
    { { label = "Any label" } },
    function(name)
      return { label = name, value = name }
    end,
    function(item)
      set_filter(S, "label", item.value)
    end
  )
end

function FILTERS.priority(S)
  local items = { { label = "Any priority" } }
  for _, priority in ipairs({ 1, 2, 3, 4, 0 }) do
    items[#items + 1] = { label = filters.PRIORITY[priority], value = priority }
  end
  pick(items, "Show issues with the priority", function(item)
    set_filter(S, "priority", item.value)
  end)
end

function FILTERS.clear(S)
  if not next(S.list.filters) then
    return notify("no filter to clear")
  end
  S.list.filters = {}
  changed(S)
end

function FILTERS.menu(S)
  pick(
    {
      { kind = "status", label = "Status…" },
      { kind = "assignee", label = "Assignee…" },
      { kind = "label", label = "Label…" },
      { kind = "priority", label = "Priority…" },
      { kind = "clear", label = "Clear the filters" },
    },
    "Change which filter?",
    function(item)
      FILTERS[item.kind](S)
    end
  )
end

-- Changes one filter of the list (`kind` is status, assignee, label, priority, clear or menu) and reads it again.
function M.filter(S, kind)
  FILTERS[kind](S)
end

-- Asks for the words and shows the search, from anywhere. Nothing opens when the question is dismissed.
function M.search()
  vim.ui.input({ prompt = "Search every Linear issue for: " }, function(text)
    text = vim.trim(text or "")
    if text == "" then
      return
    end
    local S = open_tab()
    S.stack = {}
    S.issue.epoch = S.issue.epoch + 1
    S.list.view = { kind = "search", term = text }
    S.list.data, S.list.placed = nil, nil
    swap(S, "list")
    M.load_list(S)
  end)
end

return M
