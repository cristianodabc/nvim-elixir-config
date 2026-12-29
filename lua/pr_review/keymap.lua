-- The one key table of the review tab. Each action is defined once here, and everything the user sees about keys is
-- generated from it: the buffer mappings (short keys and a <leader>gv alias for each, all with a desc), the buffer-local
-- which-key group, the hint line, the help window and the action menu.
--
-- An entry: { id, group, desc, keys, xkeys, alias, leader, leader_desc, wins, pages, hint, when, menu, run, visual,
--   always }
--   keys: short keys, a list for every window or { main = {...}, panel = {...} }; xkeys: visual-mode keys.
--   alias: the letter after PREFIX; leader: one more leader key for the same action, with its which-key label
--   leader_desc, for a key the user already presses from the global git group; wins: the windows it is mapped in ("main", "panel"; both when nil).
--   pages: the views of the main window it is mapped in (every view when nil); page_keys: other keys on some views.
--   hint: the hint-line label (string or function(ctx)); when(ctx): whether it applies at the cursor (hint and menu).
--   menu: the action-menu label (string or function(ctx)); run(S, ctx) acts; visual(S, first, last) for xkeys.
--   always: runs before the PR has loaded (close, help, refresh).
--   wins may also name "file": the buffers `o` opens (a real file or the read-only copy), mapped by apply_file; such an
--   entry runs with no session and is not part of the hint line or the menu.
local M = {}

M.PREFIX = "<leader>gv"
M.GROUP = "PR review"
M.ICON = { icon = "\u{f407}", color = "green" }
M.GROUPS = { "Navigate", "Comment", "Review", "Pull request", "View" }
-- Letters the global entry keys use after PREFIX, so no alias takes them ("I" is the issue list). The one exception is
-- "B", back to the review: its alias in the buffers `o` opens is its global key.
M.ENTRY_LETTERS = { "v", "w", "b", "n", "I", "B" }

-- The views of the main window: Files changed ("files"), one commit's diff ("commit") and the three that list things.
M.PAGES = { "conversation", "commits", "checks", "files", "commit" }
local DIFF = { "files", "commit" }
local FILES = { "files" }
local THREADS = { "files", "conversation" }
local CONVERSATION = { "conversation" }
local LISTS = { "conversation", "commits", "checks" }

local function actions()
  return require("pr_review.actions")
end

local function pr_actions()
  return require("pr_review.pr_actions")
end

local function pages()
  return require("pr_review.pages")
end

local function view()
  return require("pr_review.view")
end

local function jump(kind, forward)
  return function(S)
    local row = view().next_row(S, kind, forward)
    if row then
      vim.api.nvim_win_set_cursor(S.main_win, { row, 0 })
    end
  end
end

local function on_code(ctx)
  return ctx.where == "main" and ctx.kind == "code"
end

local function has_open(ctx)
  return #ctx.open > 0
end

local function has_own(ctx)
  return #ctx.own > 0
end

-- What `<cr>` does on an item of the Conversation, Commits and Checks views.
local OPEN_ITEM = {
  thread = "go to thread",
  commit = "open commit",
  check = "open check",
  comment = "open in browser",
  review = "open in browser",
  body = "open in browser",
  merge_action = "run it",
}

local function file_row(ctx)
  return ctx.file ~= nil and (ctx.kind == "header" or ctx.kind == "file")
end

M.KEYS = {
  -- Navigate
  {
    id = "next_file",
    pages = DIFF,
    group = "Navigate",
    desc = "Next file",
    keys = { "]f" },
    alias = "f",
    wins = { "main" },
    run = jump("header", true),
  },
  {
    id = "prev_file",
    pages = DIFF,
    group = "Navigate",
    desc = "Previous file",
    keys = { "[f" },
    alias = "F",
    wins = { "main" },
    run = jump("header", false),
  },
  {
    id = "next_hunk",
    pages = DIFF,
    group = "Navigate",
    desc = "Next hunk",
    keys = { "]c" },
    alias = "h",
    wins = { "main" },
    run = jump("hunk", true),
  },
  {
    id = "prev_hunk",
    pages = DIFF,
    group = "Navigate",
    desc = "Previous hunk",
    keys = { "[c" },
    alias = "H",
    wins = { "main" },
    run = jump("hunk", false),
  },
  {
    id = "jump",
    group = "Navigate",
    desc = "Open the file or thread under the cursor (on the Review line: submit)",
    keys = { "<cr>" },
    alias = "j",
    wins = { "panel" },
    hint = function(ctx)
      return ({ file = "open file", thread = "go to thread", status = "submit review" })[ctx.kind]
    end,
    when = function(ctx)
      return ctx.kind == "file" or ctx.kind == "thread" or ctx.kind == "status"
    end,
    run = function(S, ctx)
      view().jump(S, ctx)
    end,
  },
  {
    id = "open_item",
    group = "Navigate",
    desc = "Open the item under the cursor: a linked issue or #N in the issue screen, a thread in the diff, a commit's diff, a check or comment in the browser",
    keys = { "<cr>" },
    alias = "i",
    wins = { "main" },
    pages = LISTS,
    hint = function(ctx)
      return ctx.issue and ("open #" .. ctx.issue.number) or OPEN_ITEM[ctx.kind]
    end,
    when = function(ctx)
      return ctx.issue ~= nil or OPEN_ITEM[ctx.kind] ~= nil
    end,
    menu = function(ctx)
      if ctx.issue then
        return ("Open #%d in the issue screen"):format(ctx.issue.number)
      elseif ctx.kind == "merge_action" then
        return "Run this merge box action (asks first)"
      end
      return OPEN_ITEM[ctx.kind] and ("Open: " .. OPEN_ITEM[ctx.kind])
    end,
    run = function(S, ctx)
      pages().open_item(S, ctx)
    end,
  },
  -- Comment
  {
    id = "comment",
    group = "Comment",
    pages = FILES,
    desc = "Comment on this line in your pending review (goes out when you submit)",
    keys = { "c" },
    alias = "c",
    wins = { "main" },
    hint = "pending comment",
    when = on_code,
    menu = "Comment in your pending review",
    run = function(S, ctx)
      actions().comment(S, ctx.row, ctx.row)
    end,
  },
  {
    id = "comment_lines",
    group = "Comment",
    pages = FILES,
    desc = "Comment on a range of lines in your pending review (select with V, then c)",
    xkeys = { "c" },
    alias = "l",
    wins = { "main" },
    hint = "pending lines",
    hint_key = "V+c",
    when = on_code,
    menu = "Comment on a range of lines in your pending review",
    run = function(S)
      actions().comment_lines(S)
    end,
    visual = function(S, first, last)
      actions().comment(S, first, last)
    end,
  },
  {
    id = "comment_now",
    group = "Comment",
    pages = FILES,
    desc = "Comment now on this line or on selected lines (V, then gc): posts at once, visible to everyone (asks first)",
    keys = { "gc" },
    xkeys = { "gc" },
    alias = "G",
    wins = { "main" },
    hint = "comment now",
    when = on_code,
    menu = "Comment now (visible to everyone)",
    run = function(S, ctx)
      actions().comment_now(S, ctx.row, ctx.row)
    end,
    visual = function(S, first, last)
      actions().comment_now(S, first, last)
    end,
  },
  {
    id = "reply",
    group = "Comment",
    pages = THREADS,
    desc = "Reply in your pending review (goes out when you submit)",
    keys = { "r" },
    alias = "r",
    hint = "reply",
    when = has_open,
    menu = "Reply in your pending review",
    run = function(S, ctx)
      actions().reply(S, ctx)
    end,
  },
  {
    id = "reply_now",
    group = "Comment",
    pages = THREADS,
    desc = "Reply now: posts at once, visible to everyone (asks first)",
    keys = { "gr" },
    alias = "g",
    hint = "reply now",
    when = has_open,
    menu = "Reply now (visible to everyone)",
    run = function(S, ctx)
      actions().reply_now(S, ctx)
    end,
  },
  {
    id = "quote_reply",
    group = "Comment",
    pages = CONVERSATION,
    desc = "Reply to a comment or review of the conversation with a quote and an @mention (asks first)",
    keys = { "gq" },
    alias = "Q",
    wins = { "main" },
    hint = "quote reply",
    when = function(ctx)
      return ctx.comment ~= nil or ctx.review ~= nil
    end,
    menu = "Reply with a quote",
    run = function(S, ctx)
      actions().quote_reply(S, ctx)
    end,
  },
  {
    id = "new_comment",
    group = "Comment",
    pages = CONVERSATION,
    desc = "Write a new comment on the pull request (asks first)",
    keys = { "gn" },
    alias = "N",
    wins = { "main" },
    hint = "new comment",
    when = function(ctx)
      return ctx.page == "conversation"
    end,
    menu = "Write a comment on the pull request",
    run = function(S)
      actions().new_comment(S)
    end,
  },
  {
    id = "edit",
    group = "Comment",
    pages = THREADS,
    desc = "Edit your comment",
    keys = { "e", "E" },
    alias = "e",
    hint = "edit",
    when = has_own,
    menu = "Edit your comment",
    run = function(S, ctx)
      actions().edit(S, ctx)
    end,
  },
  {
    id = "delete",
    group = "Comment",
    pages = THREADS,
    desc = "Delete your comment (asks first)",
    keys = { "D" },
    alias = "D",
    hint = "delete",
    when = has_own,
    menu = "Delete your comment",
    run = function(S, ctx)
      actions().delete(S, ctx)
    end,
  },
  {
    id = "resolve",
    group = "Comment",
    pages = THREADS,
    desc = "Resolve or unresolve the thread",
    keys = { "X" },
    alias = "X",
    hint = function(ctx)
      return require("pr_review.context").all_resolved(ctx) and "unresolve" or "resolve"
    end,
    when = has_open,
    menu = function(ctx)
      return require("pr_review.context").all_resolved(ctx) and "Unresolve this thread"
        or "Resolve this thread"
    end,
    run = function(S, ctx)
      actions().resolve(S, ctx)
    end,
  },
  {
    id = "fold_thread",
    group = "Comment",
    pages = FILES,
    desc = "Fold or unfold the threads on this line (or click a thread's first line)",
    alias = "t",
    wins = { "main" },
    when = function(ctx)
      return ctx.where == "main" and #ctx.threads > 0
    end,
    menu = "Fold or unfold the thread",
    run = function(S, ctx)
      actions().toggle_threads(S, ctx)
    end,
  },
  -- Review
  {
    id = "submit",
    group = "Review",
    desc = "Submit the review: pick Approve, Comment or Request changes, then a summary (asks to confirm)",
    keys = { "S" },
    alias = "S",
    hint = "submit review",
    hint_when = function(ctx)
      return ctx.where == "panel" and ctx.kind ~= "status"
    end,
    when = function()
      return true
    end,
    menu = "Submit the review…",
    menu_last = true,
    run = function(S)
      actions().submit(S)
    end,
  },
  {
    id = "viewed",
    group = "Review",
    pages = FILES,
    desc = "Mark the file viewed, or not viewed",
    keys = { "x" },
    alias = "x",
    hint = "viewed",
    hint_when = file_row,
    when = function(ctx)
      return ctx.file ~= nil
    end,
    menu = "Mark the file viewed or not viewed",
    run = function(S, ctx)
      local file = ctx.file
      if not file then
        return vim.notify("PR review: no file here to mark viewed", vim.log.levels.WARN)
      end
      view().toggle_viewed(S, file)
      local path = S.pr.files[file].path
      vim.notify(
        ("PR review: %s marked %s"):format(path, S.viewed[path] and "viewed" or "not viewed")
      )
    end,
  },
  {
    id = "checkout",
    group = "Review",
    desc = "Check out the pull request locally (asks first)",
    keys = { "C" },
    alias = "C",
    run = function(S)
      require("pr_review.open").checkout(S)
    end,
  },
  {
    id = "refresh",
    group = "Review",
    desc = "Refresh from GitHub",
    keys = { "R" },
    alias = "R",
    always = true,
    run = function(S)
      view().refresh(S)
    end,
  },
  -- Pull request: act on the pull request itself. Each one reads the live state, offers only what applies, and asks
  -- first (the answer defaults to No).
  {
    id = "pr_actions",
    group = "Pull request",
    desc = "Pull request actions: merge, update, ready or draft, reviewers, close, labels and more (each asks first)",
    keys = { "A" },
    alias = "A",
    when = function()
      return true
    end,
    menu = "Pull request actions…",
    menu_last = true,
    run = function(S)
      pr_actions().menu(S)
    end,
  },
  {
    id = "pr_merge",
    group = "Pull request",
    desc = "Merge the pull request: see checks and approvals first, pick the method (asks twice when something is wrong)",
    keys = { "M" },
    alias = "M",
    run = function(S)
      pr_actions().act(S, "merge")
    end,
  },
  {
    id = "pr_draft",
    group = "Pull request",
    desc = "Mark the pull request ready for review and pick its reviewers, or convert it to a draft (asks first)",
    keys = { "gd" },
    alias = "d",
    run = function(S)
      pr_actions().toggle_draft(S)
    end,
  },
  {
    id = "pr_update",
    group = "Pull request",
    desc = "Update the branch from the base branch (asks first)",
    keys = { "gu" },
    alias = "u",
    run = function(S)
      pr_actions().act(S, "update")
    end,
  },
  -- View
  {
    id = "collapse",
    group = "View",
    pages = DIFF,
    desc = "Collapse or expand the file",
    keys = { "za" },
    alias = "z",
    wins = { "main" },
    hint = "collapse",
    when = function(ctx)
      return ctx.where == "main" and ctx.kind == "header"
    end,
    run = function(S)
      view().toggle_section(S)
    end,
  },
  {
    id = "open_file",
    group = "View",
    pages = FILES,
    desc = "Open the file at this line",
    keys = { "o" },
    alias = "o",
    wins = { "main" },
    hint = "open file",
    hint_when = function(ctx)
      return ctx.where == "main" and ctx.kind == "header"
    end,
    when = function(ctx)
      return ctx.where == "main" and ctx.file ~= nil
    end,
    menu = "Open the file at this line",
    run = function(S, ctx)
      require("pr_review.open").open(S, ctx.row)
    end,
  },
  {
    id = "back_to_review",
    group = "View",
    desc = "Back to the review, from a file opened with o (opens the pull request again when its tab was closed)",
    keys = { "gR" },
    alias = "B",
    wins = { "file" },
    run = function()
      require("pr_review.back").go()
    end,
  },
  {
    id = "permalink",
    group = "View",
    pages = FILES,
    desc = "Copy the permalink of this line",
    alias = "y",
    when = function(ctx)
      return ctx.file ~= nil
    end,
    menu = "Copy the permalink",
    run = function(S, ctx)
      actions().copy_permalink(S, ctx)
    end,
  },
  {
    id = "browser",
    group = "View",
    desc = "Open the item, the file's diff, or the pull request, in the browser",
    keys = { "gx" },
    alias = "O",
    leader = "<leader>gx",
    leader_desc = "Open on GitHub",
    menu = "Open in the browser",
    when = function()
      return true
    end,
    run = function(S, ctx)
      if ctx.url then
        vim.ui.open(ctx.url)
      elseif ctx.file then
        vim.ui.open(view().file_url(S, ctx.file))
      else
        vim.ui.open(S.pr.url)
      end
    end,
  },
  {
    id = "pr_page",
    group = "View",
    desc = "Open the pull request's own page, with its description, in the browser",
    keys = { "gX" },
    alias = "p",
    leader = "<leader>gX",
    leader_desc = "Open the pull request on GitHub",
    menu = "Open the pull request in the browser",
    when = function()
      return true
    end,
    run = function(S)
      actions().open_pull_request(S)
    end,
  },
  {
    id = "pr_link",
    group = "View",
    desc = "Copy the pull request's own link, with no line, file or comment, to the clipboard",
    keys = { "gY" },
    alias = "Y",
    leader = "<leader>gY",
    leader_desc = "Copy the pull request link",
    menu = "Copy the pull request link",
    when = function()
      return true
    end,
    run = function(S)
      actions().copy_pull_request_url(S)
    end,
  },
  {
    id = "actions",
    group = "View",
    desc = "Actions for the cursor (menu)",
    keys = { main = { "<cr>", "a" }, panel = { "a" } },
    page_keys = { conversation = { "a" }, commits = { "a" }, checks = { "a" } },
    alias = "a",
    hint = "actions",
    when = function()
      return true
    end,
    run = function(S, ctx)
      M.menu(S, ctx)
    end,
  },
  {
    id = "relative_numbers",
    group = "View",
    desc = "Toggle relative line numbers in the panel and the diff",
    keys = { "gL" },
    alias = "L",
    always = true,
    run = function(S)
      view().toggle_relative_numbers(S)
    end,
  },
  {
    id = "view_conversation",
    group = "View",
    desc = "Show Conversation: the description and the discussion (a review starts here)",
    keys = { "g1" },
    alias = "1",
    run = function(S)
      pages().show(S, "conversation")
    end,
  },
  {
    id = "view_commits",
    group = "View",
    desc = "Show Commits: the list, with each commit's diff",
    keys = { "g2" },
    alias = "2",
    run = function(S)
      pages().show(S, "commits")
    end,
  },
  {
    id = "view_checks",
    group = "View",
    desc = "Show Checks: every check with its state",
    keys = { "g3" },
    alias = "3",
    run = function(S)
      pages().show(S, "checks")
    end,
  },
  {
    id = "view_files",
    group = "View",
    desc = "Show Files changed: the diff of every file",
    keys = { "g4" },
    alias = "4",
    hint = "diff",
    -- Named on Conversation, where a review starts, so the way to the diff is in sight.
    hint_when = function(ctx)
      return ctx.where == "main" and ctx.page == "conversation"
    end,
    run = function(S)
      pages().show(S, "files")
    end,
  },
  {
    id = "view_next",
    group = "View",
    desc = "Next view: Conversation, Commits, Checks, Files changed",
    keys = { "]v" },
    alias = "]",
    run = function(S)
      pages().step(S, 1)
    end,
  },
  {
    id = "view_prev",
    group = "View",
    desc = "Previous view",
    keys = { "[v" },
    alias = "[",
    run = function(S)
      pages().step(S, -1)
    end,
  },
  {
    id = "commit_message",
    group = "View",
    desc = "Show the full message of the commit",
    keys = { "K" },
    alias = "m",
    wins = { "main" },
    pages = { "commits", "commit" },
    hint = "message",
    when = function(ctx)
      return ctx.commit ~= nil
    end,
    menu = "Show the full commit message",
    run = function(S, ctx)
      pages().show_message(S, ctx)
    end,
  },
  {
    id = "back",
    group = "View",
    desc = "Back from a commit's diff to the whole pull request",
    keys = { "<bs>" },
    alias = "P",
    wins = { "main" },
    pages = { "commit" },
    hint = "whole pull request",
    when = function(ctx)
      return ctx.page == "commit"
    end,
    menu = "Back to the whole pull request",
    run = function(S)
      pages().back(S)
    end,
  },
  {
    id = "sidebar",
    group = "View",
    desc = "Hide or show the file panel (the sidebar)",
    keys = { "gb" },
    alias = "s",
    always = true,
    run = function(S)
      require("pr_review.sidebar").toggle(S)
    end,
  },
  {
    id = "help",
    group = "View",
    desc = "Show every key",
    keys = { "?", "g?" },
    alias = "?",
    hint = "help",
    always = true,
    when = function()
      return true
    end,
    run = function(S)
      require("pr_review.help").open(S)
    end,
  },
  {
    id = "close",
    group = "View",
    desc = "Close the review tab",
    keys = { "q" },
    alias = "q",
    always = true,
    run = function(S)
      view().close(S)
    end,
  },
}

M.BY_ID = {}
for _, entry in ipairs(M.KEYS) do
  M.BY_ID[entry.id] = entry
end

-- The order of the hint line: what acts on the thing under the cursor first, help last.
M.HINT_ORDER = {
  "jump",
  "open_item",
  "view_files",
  "reply",
  "reply_now",
  "quote_reply",
  "new_comment",
  "edit",
  "delete",
  "resolve",
  "comment",
  "comment_lines",
  "comment_now",
  "viewed",
  "collapse",
  "open_file",
  "commit_message",
  "back",
  "submit",
  "actions",
  "help",
}

local function wins_of(entry)
  return entry.wins or { "main", "panel" }
end

local function pages_of(entry)
  return entry.pages or M.PAGES
end

-- Whether the entry applies in the view the context is in. The panel is the same in every view.
local function page_ok(entry, ctx)
  return ctx.where ~= "main" or vim.tbl_contains(pages_of(entry), ctx.page or "files")
end

-- The short keys of an entry in a window ("main" or "panel"), and in the view `page` when it names one.
function M.keys_in(entry, where, page)
  if where == "main" and page and entry.page_keys and entry.page_keys[page] then
    return entry.page_keys[page]
  end
  local keys = entry.keys or {}
  if keys[where] or keys.main or keys.panel then
    return keys[where] or {}
  end
  return vim.tbl_contains(wins_of(entry), where) and keys or {}
end

local function value(field, ctx)
  if type(field) == "function" then
    return field(ctx)
  end
  return field
end

-- The hint line for a context: a list of { key, label }.
function M.hint_items(ctx)
  local out = {}
  for _, id in ipairs(M.HINT_ORDER) do
    local entry = M.BY_ID[id]
    local applies = (entry.hint_when or entry.when)
    if
      vim.tbl_contains(wins_of(entry), ctx.where)
      and page_ok(entry, ctx)
      and applies
      and applies(ctx)
    then
      local key = entry.hint_key or M.keys_in(entry, ctx.where, ctx.page)[1]
      local label = value(entry.hint, ctx)
      if key and label then
        out[#out + 1] = { key, label }
      end
    end
  end
  return out
end

function M.hint_text(ctx)
  local parts = {}
  for _, item in ipairs(M.hint_items(ctx)) do
    parts[#parts + 1] = item[1] .. " " .. item[2]
  end
  return table.concat(parts, "   ")
end

-- The action menu for a context: a list of { label, entry }.
function M.menu_items(ctx)
  local out, last = {}, {}
  for _, entry in ipairs(M.KEYS) do
    if
      entry.menu
      and vim.tbl_contains(wins_of(entry), ctx.where)
      and page_ok(entry, ctx)
      and entry.when
      and entry.when(ctx)
    then
      table.insert(
        entry.menu_last and last or out,
        { label = value(entry.menu, ctx), entry = entry }
      )
    end
  end
  return vim.list_extend(out, last)
end

-- Shows the action menu for the cursor and runs the action picked.
function M.menu(S, ctx)
  local items = M.menu_items(ctx)
  if #items == 0 then
    return vim.notify("PR review: no action here", vim.log.levels.INFO)
  end
  vim.ui.select(items, {
    prompt = "PR review: what do you want to do here?",
    format_item = function(item)
      local key = item.entry.hint_key or M.keys_in(item.entry, ctx.where, ctx.page)[1]
      return key and ("%s   (%s)"):format(item.label, key) or item.label
    end,
  }, function(item)
    if item then
      item.entry.run(S, ctx)
    end
  end)
end

-- The help window's lines: every entry by group with its keys, desc and alias, then the mouse.
function M.help_lines()
  local lines = { "PR review keys", "" }
  for _, group in ipairs(M.GROUPS) do
    lines[#lines + 1] = group
    for _, entry in ipairs(M.KEYS) do
      if entry.group == group then
        local keys = {}
        for _, where in ipairs({ "main", "panel", "file" }) do
          for _, key in ipairs(M.keys_in(entry, where)) do
            if not vim.tbl_contains(keys, key) then
              keys[#keys + 1] = key
            end
          end
        end
        for _, key in ipairs(entry.xkeys or {}) do
          keys[#keys + 1] = "V+" .. key
        end
        local where = ""
        if #wins_of(entry) == 1 then
          local place = ({ panel = "file panel", file = "a file opened with o" })[wins_of(entry)[1]]
            or "diff"
          -- An entry that never reaches the diff names the views it is in instead.
          if entry.pages and not vim.tbl_contains(entry.pages, "files") then
            place = table.concat(entry.pages, ", ")
          end
          where = " (" .. place .. ")"
        end
        lines[#lines + 1] = ("  %-10s %-14s %s%s"):format(
          #keys > 0 and table.concat(keys, " ") or "-",
          M.PREFIX .. entry.alias .. (entry.leader and " " .. entry.leader or ""),
          entry.desc,
          where
        )
      end
    end
    lines[#lines + 1] = ""
  end
  vim.list_extend(lines, {
    "Mouse",
    "  click a file in the panel to open it, the Review line to submit,",
    "  and a thread's first line to fold or unfold it.",
    "",
    "Opening a file (o)",
    "  opens the real file in a local clone of the repository (the current directory's, or one in your clone",
    "  folders), so language servers attach; it asks before checking the pull request out there, and refuses a",
    "  clone with uncommitted changes. With no clone it opens a read-only copy, where they do not attach.",
    "  gR or :PRReviewBack in that file goes back to the review, and opens it again when its tab was closed.",
    "",
    "In the comment box under the line: <C-s> or :w saves, <esc><esc> or q cancels.",
    "q or <esc> closes this window.",
  })
  return lines
end

local function map(buf, mode, lhs, fn, desc, nowait)
  vim.keymap.set(
    mode,
    lhs,
    fn,
    { buffer = buf, nowait = nowait, silent = true, desc = "PR review: " .. desc }
  )
end

local function ready(S)
  return S.pr ~= nil and S.layout ~= nil
end

-- Maps every entry in the window `where` ("main" or "panel") of session `S`, short keys and aliases. The main window
-- shows several views, each its own buffer: `buf` and `page` name the one to map, the diff by default.
function M.apply(S, where, buf, page)
  buf = buf or (where == "main" and S.buf or S.panel_buf)
  page = page or "files"
  for _, entry in ipairs(M.KEYS) do
    local function run()
      if not entry.always and not ready(S) then
        return
      end
      local ctx = require("pr_review.context").current(S)
      if ctx then
        entry.run(S, ctx)
      end
    end
    local function visual()
      if not ready(S) then
        return
      end
      local first, last = vim.fn.line("v"), vim.fn.line(".")
      vim.cmd("normal! \27")
      entry.visual(S, math.min(first, last), math.max(first, last))
    end
    local mapped = vim.tbl_contains(wins_of(entry), where)
      and (where ~= "main" or vim.tbl_contains(pages_of(entry), page))
    for _, key in ipairs(mapped and M.keys_in(entry, where, page) or {}) do
      map(buf, "n", key, run, entry.desc, true)
    end
    if mapped then
      for _, key in ipairs(entry.xkeys or {}) do
        map(buf, "x", key, visual, entry.desc, true)
      end
      map(buf, "n", M.PREFIX .. entry.alias, run, entry.desc, false)
      if entry.leader then
        map(buf, "n", entry.leader, run, entry.leader_desc or entry.desc, false)
      end
      if entry.visual then
        map(buf, "x", M.PREFIX .. entry.alias, visual, entry.desc, false)
      end
    end
  end
  M.register_which_key(buf, where, page)
end

-- Maps the keys that go back to the review in a buffer `o` opened, a real file or the read-only copy: every entry that
-- lists "file" among its windows (`gR` and the alias). These buffers are ordinary editing buffers, so nothing else of
-- the review is mapped there.
function M.apply_file(buf)
  for _, entry in ipairs(M.KEYS) do
    if vim.tbl_contains(wins_of(entry), "file") then
      local function run()
        entry.run()
      end
      for _, key in ipairs(M.keys_in(entry, "file")) do
        map(buf, "n", key, run, entry.desc, true)
      end
      map(buf, "n", M.PREFIX .. entry.alias, run, entry.desc, false)
    end
  end
  M.register_which_key(buf, "file")
end

-- The buffer-local which-key spec: the group with its label and icon, then each alias with its desc.
function M.which_key_spec(buf, where, page)
  local spec = { { M.PREFIX, group = M.GROUP, icon = M.ICON, buffer = buf } }
  for _, entry in ipairs(M.KEYS) do
    if
      vim.tbl_contains(wins_of(entry), where)
      and (where ~= "main" or vim.tbl_contains(pages_of(entry), page or "files"))
    then
      spec[#spec + 1] = {
        M.PREFIX .. entry.alias,
        desc = entry.desc,
        buffer = buf,
        mode = entry.visual and { "n", "x" } or "n",
      }
      if entry.leader then
        spec[#spec + 1] = {
          entry.leader,
          desc = entry.leader_desc or entry.desc,
          buffer = buf,
          mode = "n",
        }
      end
    end
  end
  return spec
end

function M.register_which_key(buf, where, page)
  local ok, wk = pcall(require, "which-key")
  if ok and type(wk) == "table" and wk.add then
    pcall(wk.add, M.which_key_spec(buf, where, page))
  end
end

return M
