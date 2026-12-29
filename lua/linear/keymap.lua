-- The one key table of the Linear screens, in the shape of the reviewer's issue screen (pr_review.issue_keymap): each
-- action is defined once here, and the buffer mappings (the short keys and a <leader>l alias for each), the which-key
-- entries, the hint line, the cursor menu and the help window are generated from it. Motions, `/`, `n` and `N` are
-- never mapped, so they stay nvim's own.
--
-- An entry: { id, group, desc, keys, alias, pages, hint, when, menu, run }
--   pages: "list", "cycles" and "issue"; all when nil. hint: the hint-line label (string or function(ctx)); when(ctx): whether it
--   applies at the cursor (hint and menu); menu: the cursor menu's label.
-- A context is { page, view, kind, item, identifier, url, closes }: `kind` is the row's item kind (linear.list_view,
-- linear.cycle_view, linear.issue_view), `identifier` the issue `<cr>` opens, `url` where the browser key goes and
-- `closes` whether going back closes the tab.
local M = {}

M.PREFIX = "<leader>l"
M.GROUP = "Linear"
M.ICON = { icon = "◐", color = "purple" }
M.GROUPS = { "Navigate", "Show", "Filter", "View" }
M.PAGES = { "list", "cycles", "issue" }
-- Letters the global entry keys take after PREFIX (plugins/linear.lua); an alias never uses them.
M.ENTRY_LETTERS = { "l", "n", "/", "c", "C" }

local LIST = { "list" }
local LISTS = { "list", "cycles" }

local function screen()
  return require("linear.screen")
end

local function always()
  return true
end

local function show(kind)
  return function(S)
    screen().choose_view(S, kind)
  end
end

local function filter(kind)
  return function(S)
    screen().filter(S, kind)
  end
end

-- What `<cr>` does at the cursor, or nil.
local function open_label(ctx)
  if ctx.identifier then
    return "open " .. ctx.identifier
  end
  if ctx.kind == "cycle" then
    return "open " .. require("linear.cycle_view").number(ctx.item.cycle)
  end
  return ({ view = "switch", filters = "filters" })[ctx.kind]
end

M.KEYS = {
  {
    id = "open",
    group = "Navigate",
    desc = "Open what is under the cursor: a cycle, a row, a sub-issue, the parent, a related issue, or an ABC-123",
    keys = { "<cr>" },
    alias = "o",
    hint = open_label,
    when = function(ctx)
      return open_label(ctx) ~= nil
    end,
    menu = function(ctx)
      return "Open: " .. open_label(ctx)
    end,
    run = function(S, ctx)
      screen().open_item(S, ctx)
    end,
  },
  {
    id = "back",
    group = "Navigate",
    desc = "Go back: to the issue, the cycles or the list you came from; else close the tab",
    keys = { "q", "<bs>" },
    alias = "q",
    hint = function(ctx)
      return ctx.closes and "close" or "back"
    end,
    when = always,
    run = function(S)
      screen().back(S)
    end,
  },
  {
    id = "mine",
    group = "Show",
    desc = "My issues",
    keys = { "g1" },
    alias = "1",
    pages = LIST,
    run = show("mine"),
  },
  {
    id = "team",
    group = "Show",
    desc = "A team's issues",
    keys = { "g2" },
    alias = "2",
    pages = LIST,
    run = show("team"),
  },
  {
    id = "project",
    group = "Show",
    desc = "A project's issues",
    keys = { "g3" },
    alias = "3",
    pages = LIST,
    run = show("project"),
  },
  {
    id = "search",
    group = "Show",
    desc = "Search every issue for words",
    keys = { "g/", "g4" },
    alias = "4",
    pages = LIST,
    hint = "search",
    when = always,
    menu = "Search every issue",
    run = show("search"),
  },
  {
    id = "current_cycle",
    group = "Show",
    desc = "The issues of the current cycle",
    keys = { "g5" },
    alias = "5",
    pages = LISTS,
    menu = "Show the current cycle",
    when = always,
    run = function()
      screen().current_cycle()
    end,
  },
  {
    id = "cycles",
    group = "Show",
    desc = "A team's cycles: current, upcoming and past",
    keys = { "g6" },
    alias = "6",
    pages = LISTS,
    menu = "List a team's cycles",
    when = always,
    run = function()
      screen().cycles()
    end,
  },
  {
    id = "views",
    group = "Show",
    desc = "Pick what to show: my issues, a team, a project, a search or a cycle",
    keys = { "gV" },
    alias = "v",
    pages = LIST,
    menu = "Show something else…",
    when = always,
    run = show("menu"),
  },
  {
    id = "filter_status",
    group = "Filter",
    desc = "Filter by status",
    keys = { "s" },
    alias = "s",
    pages = LIST,
    hint = "status",
    when = always,
    run = filter("status"),
  },
  {
    id = "filter_assignee",
    group = "Filter",
    desc = "Filter by assignee, nobody or you",
    keys = { "ga" },
    alias = "k",
    pages = LIST,
    run = filter("assignee"),
  },
  {
    id = "filter_label",
    group = "Filter",
    desc = "Filter by label",
    keys = { "gl" },
    alias = "b",
    pages = LIST,
    run = filter("label"),
  },
  {
    id = "filter_priority",
    group = "Filter",
    desc = "Filter by priority",
    keys = { "gp" },
    alias = "p",
    pages = LIST,
    run = filter("priority"),
  },
  {
    id = "filter_menu",
    group = "Filter",
    desc = "Filters: pick which one to change",
    keys = { "F" },
    alias = "F",
    pages = LIST,
    hint = "filters",
    when = function(ctx)
      return ctx.kind ~= "filters"
    end,
    menu = "Change a filter…",
    run = filter("menu"),
  },
  {
    id = "filter_clear",
    group = "Filter",
    desc = "Clear the filters",
    keys = { "X" },
    alias = "X",
    pages = LIST,
    menu = "Clear the filters",
    when = always,
    run = filter("clear"),
  },
  {
    id = "refresh",
    group = "View",
    desc = "Fetch the list, the cycles or the issue again from Linear (:LinearRefresh)",
    keys = { "r", "R" },
    alias = "r",
    hint = "refresh",
    menu = "Refresh from Linear",
    when = always,
    run = function(S)
      screen().refresh(S)
    end,
  },
  {
    id = "browser",
    group = "View",
    desc = "Open the issue, the comment or the project under the cursor in the browser",
    keys = { "gx" },
    alias = "O",
    menu = "Open in the browser",
    when = function(ctx)
      return ctx.url ~= nil
    end,
    run = function(_, ctx)
      screen().browse(ctx)
    end,
  },
  {
    id = "copy_link",
    group = "View",
    desc = "Copy the issue's link (on the list: the issue under the cursor) to the clipboard",
    keys = { "gY" },
    alias = "Y",
    menu = "Copy the issue link",
    when = function(ctx)
      return ctx.issue_url ~= nil
    end,
    run = function(_, ctx)
      screen().copy_link(ctx)
    end,
  },
  {
    id = "menu",
    group = "View",
    desc = "Actions for the cursor (menu)",
    keys = { "a" },
    alias = "a",
    hint = "actions",
    when = always,
    run = function(S, ctx)
      M.menu(S, ctx)
    end,
  },
  {
    id = "help",
    group = "View",
    desc = "Show every key",
    keys = { "?", "g?" },
    alias = "?",
    hint = "help",
    when = always,
    run = function()
      require("pr_review.help").show({
        lines = M.help_lines(),
        groups = M.GROUPS,
        prefix = M.PREFIX,
        title = "Linear: every key",
      })
    end,
  },
}

M.BY_ID = {}
for _, entry in ipairs(M.KEYS) do
  M.BY_ID[entry.id] = entry
end

M.HINT_ORDER =
  { "open", "back", "filter_status", "filter_menu", "search", "refresh", "menu", "help" }

local function on_page(entry, page)
  return vim.tbl_contains(entry.pages or M.PAGES, page)
end

local function value(field, ctx)
  if type(field) == "function" then
    return field(ctx)
  end
  return field
end

local function applies(entry, ctx)
  return on_page(entry, ctx.page) and entry.when ~= nil and entry.when(ctx)
end

-- The hint line for a context: a list of { key, label }.
function M.hint_items(ctx)
  local out = {}
  for _, id in ipairs(M.HINT_ORDER) do
    local entry = M.BY_ID[id]
    if applies(entry, ctx) then
      out[#out + 1] = { entry.keys[1], value(entry.hint, ctx) }
    end
  end
  return out
end

-- Shows the menu of what applies at the cursor and runs the action picked.
function M.menu(S, ctx)
  local items = {}
  for _, entry in ipairs(M.KEYS) do
    if entry.menu and applies(entry, ctx) then
      items[#items + 1] = { label = value(entry.menu, ctx), entry = entry }
    end
  end
  vim.ui.select(items, {
    prompt = "Linear: what do you want to do here?",
    format_item = function(item)
      return ("%s   (%s)"):format(item.label, item.entry.keys[1])
    end,
  }, function(item)
    if item then
      item.entry.run(S, ctx)
    end
  end)
end

-- The help window's lines: every entry by group with its keys, alias and the page it works on.
function M.help_lines()
  local lines = { "Linear keys", "" }
  for _, group in ipairs(M.GROUPS) do
    lines[#lines + 1] = group
    for _, entry in ipairs(M.KEYS) do
      if entry.group == group then
        lines[#lines + 1] = ("  %-10s %-12s %s%s"):format(
          table.concat(entry.keys, " "),
          M.PREFIX .. entry.alias,
          entry.desc,
          entry.pages and (" (" .. table.concat(entry.pages, ", ") .. ")") or ""
        )
      end
    end
    lines[#lines + 1] = ""
  end
  vim.list_extend(lines, {
    "Moving and searching are nvim's own: j k gg G <c-d> <c-u>, / then n and N.",
    "On the list, <cr> on the view row or the filter row changes it.",
    "Anywhere: <leader>ll the list, <leader>ln an issue by ABC-123 or link, <leader>l/ a search,",
    "<leader>lc the current cycle, <leader>lC a team's cycles.",
    "Nothing here changes an issue. q or <esc> closes this window.",
  })
  return lines
end

-- Maps every entry of `page` in its buffer: the short keys and the alias, with the aliases in which-key.
function M.apply(S, buf, page)
  local spec = { { M.PREFIX, group = M.GROUP, icon = M.ICON, buffer = buf } }
  for _, entry in ipairs(M.KEYS) do
    if on_page(entry, page) then
      local function run()
        local ctx = screen().context(S)
        if ctx then
          entry.run(S, ctx)
        end
      end
      local function map(lhs, nowait)
        vim.keymap.set(
          "n",
          lhs,
          run,
          { buffer = buf, nowait = nowait, silent = true, desc = "Linear: " .. entry.desc }
        )
      end
      for _, key in ipairs(entry.keys) do
        map(key, true)
      end
      map(M.PREFIX .. entry.alias, false)
      spec[#spec + 1] = { M.PREFIX .. entry.alias, desc = entry.desc, buffer = buf, mode = "n" }
    end
  end
  local ok, wk = pcall(require, "which-key")
  if ok and type(wk) == "table" and wk.add then
    pcall(wk.add, spec)
  end
end

return M
