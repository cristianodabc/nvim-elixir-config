-- The one key table of the issue screen, in the shape of the review tab's (pr_review.keymap): each action is defined
-- once here, and the buffer mappings (short keys and a <leader>gv alias for each), the which-key entries, the hint line,
-- the cursor menu and the help window are generated from it. The review tab's `<leader>gx` and `<leader>gY` stay its
-- own: here `gx` and `gY` (and their aliases) do the same.
--
-- An entry: { id, group, desc, keys, alias, pages, hint, when, menu, run }
--   pages: "list" (the issue list) and "issue" (one issue); both when nil. hint: the hint-line label (string or
--   function(ctx)); when(ctx): whether it applies at the cursor (hint and menu); menu: the cursor menu's label.
-- A context is { page, row, col, kind, item, ref, url, number }: `kind` is the item kind of the row ("state",
-- "filters", "issue" on the list; "head", "body", "comment", "event", "issue_action" on an issue), `ref` the issue or
-- pull request reference under the cursor (pr_review.issue_ref), `url` where the browser key goes.
local M = {}

M.PREFIX = "<leader>gv"
M.GROUP = "Issues"
M.ICON = { icon = "\u{f41b}", color = "green" }
M.GROUPS = { "Navigate", "Filter", "Issue", "View" }
M.PAGES = { "list", "issue" }
-- Letters the global entry keys take after PREFIX (pr_review.keymap.ENTRY_LETTERS, and I for the issue list).
M.ENTRY_LETTERS = { "v", "w", "b", "n", "I", "B" }

local LIST = { "list" }
local ISSUE = { "issue" }

local function screen()
  return require("pr_review.issue_screen")
end

local function actions()
  return require("pr_review.issue_actions")
end

local function filter(kind)
  return function(S)
    screen().filter(S, kind)
  end
end

local function on_issue_page(ctx)
  return ctx.page == "issue"
end

local function always()
  return true
end

-- What `<cr>` does at the cursor, or nil.
local function open_label(ctx)
  if ctx.page == "list" then
    return ({ issue = "open issue", state = "state", filters = "filters" })[ctx.kind]
  end
  if ctx.ref then
    return "open #" .. ctx.ref.number
  elseif ctx.kind == "issue_action" then
    return "run it"
  end
end

local function act(id)
  return function(S)
    actions().act(S, id)
  end
end

M.KEYS = {
  -- Navigate
  {
    id = "open",
    group = "Navigate",
    desc = "Open the issue under the cursor; on an issue, the #N, owner/name#N or issue or pull request link under it",
    keys = { "<cr>" },
    alias = "j",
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
    desc = "Back to the issue list",
    keys = { "<bs>" },
    alias = "P",
    pages = ISSUE,
    hint = "issue list",
    when = always,
    menu = "Back to the issue list",
    run = function(S)
      screen().show_list(S)
    end,
  },
  -- Filter
  {
    id = "state",
    group = "Filter",
    desc = "Show open, closed or all issues",
    keys = { "s" },
    alias = "s",
    pages = LIST,
    hint = "state",
    when = function(ctx)
      return ctx.kind ~= "state"
    end,
    menu = "Show open, closed or all issues",
    run = filter("state"),
  },
  {
    id = "filter_label",
    group = "Filter",
    desc = "Filter by a label",
    keys = { "gl" },
    alias = "l",
    pages = LIST,
    run = filter("label"),
  },
  {
    id = "filter_assignee",
    group = "Filter",
    desc = "Filter by an assignee, nobody or you",
    keys = { "ga" },
    alias = "k",
    pages = LIST,
    run = filter("assignee"),
  },
  {
    id = "filter_author",
    group = "Filter",
    desc = "Filter by the author's login",
    keys = { "gw" },
    alias = "U",
    pages = LIST,
    run = filter("author"),
  },
  {
    id = "filter_text",
    group = "Filter",
    desc = "Search the title and body (GitHub search words and qualifiers)",
    keys = { "g/" },
    alias = "/",
    pages = LIST,
    run = filter("text"),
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
    desc = "Clear the label, assignee, author and search filters",
    keys = { "X" },
    alias = "X",
    pages = LIST,
    menu = "Clear the filters",
    when = always,
    run = filter("clear"),
  },
  -- Issue: each reads the issue's live state, offers only what applies, and asks first (the answer defaults to No).
  {
    id = "comment",
    group = "Issue",
    desc = "Write a comment on the issue (asks first)",
    keys = { "gn" },
    alias = "N",
    pages = ISSUE,
    hint = "comment",
    when = on_issue_page,
    menu = "Write a comment",
    run = act("comment"),
  },
  {
    id = "close",
    group = "Issue",
    desc = "Close the issue as completed or not planned, or reopen it (asks first)",
    keys = { "x" },
    alias = "x",
    pages = ISSUE,
    hint = function(ctx)
      return ctx.state == "CLOSED" and "reopen" or "close"
    end,
    when = on_issue_page,
    menu = function(ctx)
      return ctx.state == "CLOSED" and "Reopen the issue" or "Close the issue…"
    end,
    run = function(S)
      actions().close_or_reopen(S)
    end,
  },
  {
    id = "title",
    group = "Issue",
    desc = "Edit the title (asks first)",
    keys = { "T" },
    alias = "t",
    pages = ISSUE,
    when = on_issue_page,
    menu = "Edit the title",
    run = act("title"),
  },
  {
    id = "description",
    group = "Issue",
    desc = "Edit the description (asks first)",
    keys = { "E" },
    alias = "e",
    pages = ISSUE,
    when = on_issue_page,
    menu = "Edit the description",
    run = act("description"),
  },
  {
    id = "labels_add",
    group = "Issue",
    desc = "Add labels (asks first)",
    keys = { "gl" },
    alias = "L",
    pages = ISSUE,
    when = on_issue_page,
    menu = "Add labels",
    run = act("labels_add"),
  },
  {
    id = "labels_remove",
    group = "Issue",
    desc = "Remove a label (asks first)",
    keys = { "gL" },
    alias = "r",
    pages = ISSUE,
    when = on_issue_page,
    menu = "Remove a label",
    run = act("labels_remove"),
  },
  {
    id = "assign",
    group = "Issue",
    desc = "Assign people, picked from who can be assigned (asks first)",
    keys = { "ga" },
    alias = "p",
    pages = ISSUE,
    when = on_issue_page,
    menu = "Assign people",
    run = act("assignees_add"),
  },
  {
    id = "unassign",
    group = "Issue",
    desc = "Remove an assignee (asks first)",
    keys = { "gA" },
    alias = "u",
    pages = ISSUE,
    when = on_issue_page,
    menu = "Remove an assignee",
    run = act("assignees_remove"),
  },
  {
    id = "milestone",
    group = "Issue",
    desc = "Set or clear the milestone (asks first)",
    keys = { "gm" },
    alias = "m",
    pages = ISSUE,
    when = on_issue_page,
    menu = "Set the milestone",
    run = act("milestone"),
  },
  {
    id = "issue_actions",
    group = "Issue",
    desc = "Issue actions: everything that applies to the issue now (each asks first)",
    keys = { "A" },
    alias = "A",
    pages = ISSUE,
    hint = "issue actions",
    when = on_issue_page,
    run = function(S)
      actions().menu(S)
    end,
  },
  -- View
  {
    id = "browser",
    group = "View",
    desc = "Open the issue, the comment or the list in the browser",
    keys = { "gx" },
    alias = "O",
    menu = "Open in the browser",
    when = always,
    run = function(S, ctx)
      screen().browse(S, ctx)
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
      return ctx.page == "issue" or ctx.number ~= nil
    end,
    run = function(S, ctx)
      screen().copy_link(S, ctx)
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
    id = "refresh",
    group = "View",
    desc = "Refresh from GitHub",
    keys = { "R" },
    alias = "R",
    run = function(S)
      screen().refresh(S)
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
        title = "Issues: every key",
      })
    end,
  },
  {
    id = "quit",
    group = "View",
    desc = "Close the issue tab",
    keys = { "q" },
    alias = "q",
    run = function(S)
      screen().close(S)
    end,
  },
}

M.BY_ID = {}
for _, entry in ipairs(M.KEYS) do
  M.BY_ID[entry.id] = entry
end

M.HINT_ORDER =
  { "open", "back", "comment", "close", "state", "filter_menu", "issue_actions", "menu", "help" }

local function pages_of(entry)
  return entry.pages or M.PAGES
end

local function value(field, ctx)
  if type(field) == "function" then
    return field(ctx)
  end
  return field
end

local function applies(entry, ctx)
  return vim.tbl_contains(pages_of(entry), ctx.page) and entry.when ~= nil and entry.when(ctx)
end

-- The hint line for a context: a list of { key, label }.
function M.hint_items(ctx)
  local out = {}
  for _, id in ipairs(M.HINT_ORDER) do
    local entry = M.BY_ID[id]
    if applies(entry, ctx) then
      local label = value(entry.hint, ctx)
      if label then
        out[#out + 1] = { entry.keys[1], label }
      end
    end
  end
  return out
end

-- The cursor menu for a context: a list of { label, entry }.
function M.menu_items(ctx)
  local out = {}
  for _, entry in ipairs(M.KEYS) do
    if entry.menu and applies(entry, ctx) then
      out[#out + 1] = { label = value(entry.menu, ctx), entry = entry }
    end
  end
  return out
end

-- Shows the cursor menu and runs the action picked.
function M.menu(S, ctx)
  local items = M.menu_items(ctx)
  vim.ui.select(items, {
    prompt = "Issues: what do you want to do here?",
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
  local lines = { "Issue screen keys", "" }
  for _, group in ipairs(M.GROUPS) do
    lines[#lines + 1] = group
    for _, entry in ipairs(M.KEYS) do
      if entry.group == group then
        local where = ""
        if #pages_of(entry) == 1 then
          where = pages_of(entry)[1] == "list" and " (issue list)" or " (issue page)"
        end
        lines[#lines + 1] = ("  %-10s %-14s %s%s"):format(
          table.concat(entry.keys, " "),
          M.PREFIX .. entry.alias,
          entry.desc,
          where
        )
      end
    end
    lines[#lines + 1] = ""
  end
  vim.list_extend(lines, {
    "On the list, <cr> on the state row picks open, closed or all, and on the filter row picks a filter.",
    "On an issue, <cr> on a row of the box at the end runs it.",
    "In the comment box: <C-s> or :w saves, <esc><esc> or q cancels.",
    "q or <esc> closes this window.",
  })
  return lines
end

local function map(buf, lhs, fn, desc, nowait)
  vim.keymap.set(
    "n",
    lhs,
    fn,
    { buffer = buf, nowait = nowait, silent = true, desc = "Issues: " .. desc }
  )
end

-- Maps every entry of `page` in its buffer: the short keys and the alias.
function M.apply(S, buf, page)
  for _, entry in ipairs(M.KEYS) do
    if vim.tbl_contains(pages_of(entry), page) then
      local function run()
        local ctx = screen().context(S)
        if ctx then
          entry.run(S, ctx)
        end
      end
      for _, key in ipairs(entry.keys) do
        map(buf, key, run, entry.desc, true)
      end
      map(buf, M.PREFIX .. entry.alias, run, entry.desc, false)
    end
  end
  local ok, wk = pcall(require, "which-key")
  if ok and type(wk) == "table" and wk.add then
    pcall(wk.add, M.which_key_spec(buf, page))
  end
end

-- The buffer-local which-key spec: the group with its label and icon, then each alias with its desc.
function M.which_key_spec(buf, page)
  local spec = { { M.PREFIX, group = M.GROUP, icon = M.ICON, buffer = buf } }
  for _, entry in ipairs(M.KEYS) do
    if vim.tbl_contains(pages_of(entry), page) then
      spec[#spec + 1] = { M.PREFIX .. entry.alias, desc = entry.desc, buffer = buf, mode = "n" }
    end
  end
  return spec
end

return M
