-- GitHub notifications inside the editor: a poll of the unread inbox, a statusline badge, a toast for what is new, and
-- a popup (`<leader>gn`) that opens the item behind a notification.
--
-- Polling: the first poll runs a few seconds after startup, then one every 60 seconds, never faster than the
-- X-Poll-Interval GitHub sends. The notifications REST endpoint is read with `gh api --include`, unread only, 50 a page
-- and at most MAX_PAGES pages. The first page carries If-Modified-Since and If-None-Match from the last answer, so an
-- inbox that did not change answers 304 and costs nothing. A failing `gh` (signed out, offline) is warned about once and
-- retried with a growing delay; the first success after it is quiet. Nothing blocks: every call is asynchronous.
--
-- Badge: `status()` is the unread count for lualine, empty at zero. A click on it opens the popup.
-- Toast: a poll that finds notifications not seen before in this session shows one `vim.notify` with up to three of them
-- as "reason owner/repo#number title" and "+N more". The first poll only records what is there. A toast never carries
-- comment text or a URL.
-- Popup: the unread notifications grouped by repository, newest first, drawn like the pull request picker. `<cr>` opens
-- the item (a pull request in the review view, anything else in the browser, CI on the Actions page) and never marks
-- anything read; `m` marks the thread under the cursor read on GitHub; `r` refreshes now. A pull request notification
-- whose reason is a mention, a team mention or a comment goes on to its latest comment (pr_review.comment_jump).
--
-- `normalize`, `rows`, `fresh`, `delay`, `toast`, `web_url`, `comment_ref` and `split_response` are pure, so checks feed
-- them fixture JSON with a pinned clock.
local gh = require("pr_review.gh")
local icons = require("pr_review.icons")
local list = require("pr_review.list")

local M = {}

M.PER_PAGE = 50
M.MAX_PAGES = 3
M.FIRST_DELAY = 3
M.INTERVAL = 60
M.MAX_BACKOFF = 900
M.SLACK = 120
M.TOAST_ITEMS = 3
M.TITLE_WIDTH = 60
M.REASON_WIDTH = 16
M.EMPTY = "PR review: no unread notifications"
M.NOT_YET = "PR review: no notifications fetched yet, checking GitHub…"

-- `M.now` is the clock; checks pin it.
M.now = os.time

local REASONS = {
  review_requested = { "review requested", "PRReviewWait" },
  comment = { "comment", "PRReviewThreadBar" },
  mention = { "mention", "PRReviewSection" },
  team_mention = { "mention", "PRReviewSection" },
  author = { "author", "PRReviewMeta" },
  subscribed = { "subscribed", "PRReviewMeta" },
  ci_activity = { "CI", "PRReviewBranch" },
  assign = { "assigned", "PRReviewSection" },
  state_change = { "state change", "PRReviewMeta" },
  approval_requested = { "approval requested", "PRReviewWait" },
  security_alert = { "security alert", "PRReviewFail" },
}

-- The label and highlight group of a reason GitHub names; one it does not know shows its own words.
function M.reason(reason)
  local known = REASONS[reason or ""]
  if known then
    return known[1], known[2]
  end
  return ((reason or "?"):gsub("_", " ")), "PRReviewMeta"
end

-- The kind and number a notification's subject URL names: `pull`, `issue` or `discussion` with its number, else nil.
local KINDS = { pulls = "pull", issues = "issue", discussions = "discussion" }
function M.target(url)
  local segment, number = (url or ""):match("/(%a+)/(%d+)/?$")
  local kind = KINDS[segment or ""]
  if kind then
    return kind, tonumber(number)
  end
end

-- A notification from the REST list reduced to what the views use. Comment text and the rest of the payload are dropped
-- here on purpose; only the API URL of the latest comment stays, to go to it.
function M.normalize(raw)
  local subject = raw.subject or {}
  local repo = raw.repository
  local full = type(repo) == "table" and repo.full_name or repo
  local owner, name = (full or ""):match("^([^/]+)/(.+)$")
  local kind, number = M.target(subject.url)
  return {
    id = tostring(raw.id),
    reason = raw.reason,
    owner = owner,
    name = name,
    repo = owner and full or nil,
    title = subject.title or "",
    type = subject.type,
    api_url = subject.url,
    comment_url = subject.latest_comment_url,
    kind = kind,
    number = number,
    updated_at = raw.updated_at,
  }
end

-- The page to open in the browser: a pull request, an issue or a discussion by number, a commit by sha, the Actions page
-- of a CI notification, else the repository.
function M.web_url(item)
  local base = "https://github.com/" .. (item.repo or "")
  if item.kind == "pull" then
    return ("%s/pull/%d"):format(base, item.number)
  elseif item.kind == "issue" then
    return ("%s/issues/%d"):format(base, item.number)
  elseif item.kind == "discussion" then
    return ("%s/discussions/%d"):format(base, item.number)
  end
  local sha = (item.api_url or ""):match("/commits/(%x+)$")
  if sha then
    return ("%s/commit/%s"):format(base, sha)
  elseif item.type == "CheckSuite" or item.reason == "ci_activity" then
    return base .. "/actions"
  elseif item.type == "Release" then
    return base .. "/releases"
  end
  return base
end

-- `owner/repo#number`, or `owner/repo` when the subject has no number.
function M.ref(item)
  local repo = item.repo or "?"
  return item.number and ("%s#%d"):format(repo, item.number) or repo
end

-- The state icon of a row: its name in pr_review.icons and its highlight group.
local function icon_for(item)
  if item.type == "PullRequest" then
    return "open", "PRReviewStateOpen"
  elseif item.type == "Issue" then
    return "commented", "PRReviewStateOpen"
  elseif item.type == "CheckSuite" then
    if (item.title or ""):lower():find("fail", 1, true) then
      return "fail", "PRReviewFail"
    end
    return "wait", "PRReviewWait"
  elseif item.type == "Commit" then
    return "commit", "PRReviewMeta"
  end
  return "pending", "PRReviewMeta"
end

local function epoch(item)
  return list.epoch(item.updated_at) or 0
end

local function row_for(item, now)
  local chunks = {}
  local function add(text, group)
    chunks[#chunks + 1] = { text, group or "PRReviewMeta" }
  end
  local label, group = M.reason(item.reason)
  local icon, icon_group = icon_for(item)
  add("    ")
  add(icons.get(icon) .. " ", icon_group)
  add(("%-" .. M.REASON_WIDTH .. "s"):format(label), group)
  add("  ")
  add(item.title, "PRReviewTitle")
  add(("  %s %s"):format(M.ref(item), list.ago(item.updated_at, now)))
  local text = {}
  for _, chunk in ipairs(chunks) do
    text[#text + 1] = chunk[1]
  end
  return {
    id = item.id,
    item = item,
    owner = item.owner,
    name = item.name,
    number = item.number,
    text = table.concat(text),
    chunks = chunks,
  }
end

-- The popup rows for normalized items: a quiet heading per repository with its count (repositories by their latest
-- update), then its notifications newest first. A notification row: { id, item, owner, name, number, text, chunks }. A
-- heading row: { heading = true, owner, name, count, text }; it is never opened.
function M.rows(items, now)
  local repos, order = {}, {}
  for index, item in ipairs(items) do
    local key = item.repo or "?"
    local repo = repos[key]
    if not repo then
      repo =
        { key = key, owner = item.owner, name = item.name, items = {}, newest = -1, first = index }
      repos[key] = repo
      order[#order + 1] = repo
    end
    local time = epoch(item)
    repo.newest = math.max(repo.newest, time)
    repo.items[#repo.items + 1] = { time = time, index = index, item = item }
  end
  table.sort(order, function(a, b)
    if a.newest ~= b.newest then
      return a.newest > b.newest
    end
    return a.first < b.first
  end)
  local rows = {}
  for _, repo in ipairs(order) do
    table.sort(repo.items, function(a, b)
      if a.time ~= b.time then
        return a.time > b.time
      end
      return a.index < b.index
    end)
    rows[#rows + 1] = {
      heading = true,
      owner = repo.owner,
      name = repo.name,
      count = #repo.items,
      text = ("  ── %s · %d ──"):format(repo.key, #repo.items),
    }
    for _, entry in ipairs(repo.items) do
      rows[#rows + 1] = row_for(entry.item, now)
    end
  end
  return rows
end

-- The popup title: the unread count and the keys.
function M.title(count, truncated)
  return ("Notifications · %d%s unread · enter opens · m marks read · r refreshes"):format(
    count,
    truncated and "+" or ""
  )
end

-- What identifies a notification for "seen before": the thread and its last activity, so a new comment on a thread
-- already shown counts as new, while an unchanged one never does.
function M.key(item)
  return item.id .. "@" .. (item.updated_at or "")
end

-- The notifications whose key is not in `seen` (a set), newest first. `since` (epoch) leaves out those last updated
-- before it: an old unread notification that slides into the fetched pages when the inbox shrinks is not news.
function M.fresh(seen, items, since)
  local out = {}
  for _, item in ipairs(items) do
    if not seen[M.key(item)] and (not since or epoch(item) >= since) then
      out[#out + 1] = item
    end
  end
  table.sort(out, function(a, b)
    return epoch(a) > epoch(b)
  end)
  return out
end

-- Adds the keys of `items` to the set `seen`.
function M.remember(seen, items)
  for _, item in ipairs(items) do
    seen[M.key(item)] = true
  end
end

local function cut(text, width)
  if vim.fn.strchars(text) <= width then
    return text
  end
  return vim.fn.strcharpart(text, 0, width - 1) .. "…"
end

-- The toast for new notifications (newest first): up to TOAST_ITEMS lines of "reason owner/repo#number title", the title
-- cut to TITLE_WIDTH characters, then "+N more". Only reasons, names and titles: no comment text and no URL.
function M.toast(items)
  local lines = {}
  for i = 1, math.min(#items, M.TOAST_ITEMS) do
    local item = items[i]
    local label = M.reason(item.reason)
    lines[#lines + 1] = ("%s %s %s"):format(label, M.ref(item), cut(item.title, M.TITLE_WIDTH))
  end
  if #items > M.TOAST_ITEMS then
    lines[#lines + 1] = ("+%d more"):format(#items - M.TOAST_ITEMS)
  end
  return table.concat(lines, "\n")
end

-- Seconds until the next poll: the base interval, never below the X-Poll-Interval GitHub sent, and after failures
-- doubling for each one up to MAX_BACKOFF.
function M.delay(poll_interval, failures)
  local base = math.max(M.INTERVAL, tonumber(poll_interval) or 0)
  if (failures or 0) > 0 then
    return math.floor(math.min(base * 2 ^ failures, math.max(M.MAX_BACKOFF, base)))
  end
  return base
end

-- Splits the output of `gh api --include` into the status code, the headers (names in lower case) and the body.
function M.split_response(out)
  out = out or ""
  local head, body = out:match("^(.-)\r?\n\r?\n(.*)$")
  if not head then
    head, body = out, ""
  end
  local headers = {}
  for line in head:gmatch("[^\r\n]+") do
    local name, value = line:match("^([^:%s]+):%s*(.-)%s*$")
    if name then
      headers[name:lower()] = value
    end
  end
  return tonumber(head:match("^HTTP/%S+%s+(%d+)")), headers, body
end

-- True when the response says another page follows.
function M.has_next(headers)
  return (headers.link or ""):find('rel="next"', 1, true) ~= nil
end

local state = {
  items = nil, -- the unread notifications of the last good poll, normalized; nil until one succeeded
  truncated = false,
  seen = {},
  primed = false, -- the first poll only records
  polled_at = nil,
  modified = nil,
  etag = nil,
  poll_interval = nil,
  failures = 0,
  warned = false,
  waiting = nil, -- the callbacks of the poll in flight
  timer = nil,
  picker = nil,
}

-- Forgets everything, for checks.
function M.reset()
  M.stop()
  state = {
    seen = {},
    primed = false,
    failures = 0,
    warned = false,
  }
end

function M.count()
  return state.items and #state.items or 0
end

function M.items()
  return state.items
end

function M.failures()
  return state.failures
end

-- Milliseconds until the next poll, or nil when polling is not started; for checks.
function M.due_in()
  return state.timer and state.timer:get_due_in() or nil
end

-- The statusline text: the bell and the unread count, a plus when more is unread than was fetched; empty at zero.
function M.status()
  local count = M.count()
  if count == 0 then
    return ""
  end
  return ("%s %d%s"):format(icons.get("bell"), count, state.truncated and "+" or "")
end

-- The badge color for lualine: the foreground of the wait color, read when drawn so a color scheme change shows.
function M.color()
  local ok, spec = pcall(vim.api.nvim_get_hl, 0, { name = "PRReviewWait", link = false })
  return ok and spec and spec.fg and { fg = ("#%06x"):format(spec.fg) } or nil
end

local function redraw_status()
  local lualine = package.loaded["lualine"]
  if lualine and lualine.refresh then
    pcall(lualine.refresh)
  end
  pcall(vim.cmd, "redrawstatus")
end

local function plain_error(err)
  if gh.is_missing(err) then
    return gh.MISSING
  elseif gh.is_auth_error(err) then
    return gh.LOGGED_OUT
  end
  return err
end

-- Reads one page: the first with the conditional headers of the last answer.
local function fetch(page, cb)
  local args = { "api", "--include" }
  if page == 1 and state.items then
    if state.modified then
      vim.list_extend(args, { "-H", "If-Modified-Since: " .. state.modified })
    end
    if state.etag then
      vim.list_extend(args, { "-H", "If-None-Match: " .. state.etag })
    end
  end
  args[#args + 1] = ("notifications?per_page=%d&page=%d"):format(M.PER_PAGE, page)
  gh.runner(args, nil, cb)
end

local schedule

-- The poll is over: keep the answer, find what is new, toast it, and plan the next poll.
local function finish(err, items, truncated)
  local waiting = state.waiting or {}
  state.waiting = nil
  if err then
    state.failures = state.failures + 1
    if not state.warned then
      state.warned = true
      vim.notify("PR review: notifications: " .. plain_error(err), vim.log.levels.WARN)
    end
  else
    state.failures = 0
    state.warned = false
    if items then
      local since = state.polled_at and state.polled_at - M.SLACK or nil
      local fresh = state.primed and M.fresh(state.seen, items, since) or {}
      M.remember(state.seen, items)
      state.items, state.truncated, state.primed = items, truncated, true
      if #fresh > 0 then
        vim.notify(M.toast(fresh), vim.log.levels.INFO)
      end
    end
    state.polled_at = M.now()
  end
  schedule(M.delay(state.poll_interval, state.failures))
  redraw_status()
  for _, cb in ipairs(waiting) do
    cb(err and plain_error(err) or nil, items ~= nil)
  end
end

-- Polls now and calls `cb(err)` when done. A poll already in flight answers every caller.
function M.poll(cb)
  if state.waiting then
    state.waiting[#state.waiting + 1] = cb
    return
  end
  state.waiting = { cb }
  local items = {}
  local function page(n)
    fetch(n, function(err, out)
      if err and n == 1 and err:find("HTTP 304", 1, true) then
        return finish(nil, nil)
      elseif err then
        return finish(err)
      end
      local status, headers, body = M.split_response(out)
      if status == 304 then
        return finish(nil, nil)
      end
      local ok, data = pcall(vim.json.decode, body, { luanil = { object = true, array = true } })
      if not ok or type(data) ~= "table" then
        return finish("could not read the GitHub response")
      end
      if n == 1 then
        state.modified, state.etag = headers["last-modified"], headers["etag"]
        state.poll_interval = headers["x-poll-interval"]
      end
      for _, raw in ipairs(data) do
        items[#items + 1] = M.normalize(raw)
      end
      if M.has_next(headers) then
        if n < M.MAX_PAGES then
          return page(n + 1)
        end
        return finish(nil, items, true)
      end
      finish(nil, items, false)
    end)
  end
  page(1)
end

-- Plans the next poll `seconds` from now; with no timer (not started) nothing runs by itself.
function schedule(seconds)
  if not state.timer then
    return
  end
  state.timer:stop()
  state.timer:start(
    seconds * 1000,
    0,
    vim.schedule_wrap(function()
      M.poll()
    end)
  )
end

-- Starts polling: the first poll after FIRST_DELAY seconds, then at the delay each answer asks for.
function M.start()
  if state.timer then
    return
  end
  state.timer = vim.uv.new_timer()
  state.timer:unref()
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("PRReviewNotifications", { clear = true }),
    callback = M.stop,
  })
  schedule(M.FIRST_DELAY)
end

-- Stops the timer for good.
function M.stop()
  local timer = state.timer
  state.timer = nil
  if timer then
    timer:stop()
    if not timer:is_closing() then
      timer:close()
    end
  end
end

-- The picker is open and drawn from the current notifications: its rows and its title.
local function redraw_picker(picker)
  picker = picker or state.picker
  if not picker or picker.closed then
    return
  end
  picker.title = M.title(M.count(), state.truncated)
  picker:refresh()
end

-- The comment a notification is about, as pr_review.comment_jump reads it, or nil. Only a mention, a team mention or a
-- comment names one: on other reasons (review requested, state change ...) the latest comment is not the cause.
local COMMENT_REASONS = { mention = true, team_mention = true, comment = true }
function M.comment_ref(item)
  if COMMENT_REASONS[item.reason or ""] then
    return require("pr_review.comment_jump").parse(item.comment_url)
  end
end

-- Opens the item behind a notification. A pull request opens in the review view on that pull request, and a mention or a
-- comment goes on to the comment itself; when that comment cannot be found a short notice says so and the pull request
-- stays open as usual. Anything else opens in the browser. Nothing is marked read.
function M.open_item(item)
  if item.type == "PullRequest" and item.kind == "pull" and item.repo then
    local ref = M.comment_ref(item)
    local target = ("%s#%d"):format(item.repo, item.number)
    if not ref then
      return require("pr_review").open(target)
    end
    return require("pr_review").open(target, function(err, S)
      if err or not S then
        return
      end
      require("pr_review.comment_jump").go(S, ref, function(ok, why)
        if not ok then
          vim.notify(
            ("PR review: could not go to the comment (%s); the pull request is open as usual"):format(
              why
            ),
            vim.log.levels.WARN
          )
        end
      end)
    end)
  end
  vim.ui.open(M.web_url(item))
end

-- Marks the thread read on GitHub and drops it from the list and the count; `cb(err)` when done.
function M.mark_read(item, cb)
  gh.runner({ "api", "-X", "PATCH", "notifications/threads/" .. item.id }, nil, function(err)
    if err then
      vim.notify(
        "PR review: could not mark the notification read: " .. plain_error(err),
        vim.log.levels.WARN
      )
      return cb and cb(err)
    end
    local kept = {}
    for _, other in ipairs(state.items or {}) do
      if other.id ~= item.id then
        kept[#kept + 1] = other
      end
    end
    state.items = kept
    redraw_status()
    if cb then
      cb()
    end
  end)
end

local function format_row(row, supports_chunks)
  if supports_chunks then
    if row.heading then
      return { { row.text, "PRReviewMeta" } }
    end
    return row.chunks
  end
  return row.text
end

-- Picks what to do with a chosen row: a heading does nothing, a notification opens.
local function choose(row)
  if row and not row.heading and row.item then
    M.open_item(row.item)
  end
end

-- The picker options for snacks: rows drawn from the live notifications, `<cr>` that ignores a heading, `m` and `r`, and
-- the picker footer keys the way the pull request list shows them.
local function picker_options()
  local keys = {
    ["<cr>"] = { "confirm", mode = { "i", "n" }, desc = "open" },
    ["m"] = { "pr_mark", mode = "n", desc = "mark read" },
    ["r"] = { "pr_refresh", mode = "n", desc = "refresh" },
  }
  return {
    focus = "list",
    finder = function()
      local items = {}
      for idx, row in ipairs(M.rows(state.items or {}, M.now())) do
        local item = setmetatable({}, { __index = row })
        item.text = row.text
        item.item = row
        item.idx = idx
        items[#items + 1] = item
      end
      return items
    end,
    format = function(item)
      local chunks = format_row(item.item, true)
      return type(chunks) == "string" and { { chunks } } or chunks
    end,
    on_show = function(picker)
      state.picker = picker
    end,
    actions = {
      confirm = function(picker, item)
        local row = item and (item.item or item)
        if not row or row.heading then
          return
        end
        picker:close()
        vim.schedule(function()
          choose(row)
        end)
      end,
      pr_mark = function(picker, item)
        local row = item and (item.item or item)
        if not row or row.heading or not row.item then
          return
        end
        M.mark_read(row.item, function(err)
          if err then
            return
          end
          if M.count() == 0 then
            picker:close()
            return vim.notify(M.EMPTY, vim.log.levels.INFO)
          end
          redraw_picker(picker)
        end)
      end,
      pr_refresh = function(picker)
        M.poll(function(_, changed)
          if changed then
            redraw_picker(picker)
          end
        end)
      end,
    },
    win = {
      input = { keys = keys, footer_keys = { "<cr>", "m", "r" } },
      list = { keys = keys },
    },
  }
end

local function show()
  local items = state.items or {}
  if #items == 0 then
    return vim.notify(M.EMPTY, vim.log.levels.INFO)
  end
  local rows = M.rows(items, M.now())
  vim.ui.select(rows, {
    prompt = M.title(#items, state.truncated),
    format_item = format_row,
    snacks = picker_options(),
  }, choose)
end

-- The popup: opens at once from the last poll and refreshes quietly in the background. With nothing fetched yet it says
-- so, polls, and opens when the answer is in.
function M.popup()
  if not state.items then
    vim.notify(M.NOT_YET, vim.log.levels.INFO)
    return M.poll(function(err)
      if not err then
        show()
      end
    end)
  end
  show()
  M.poll(function(_, changed)
    if changed then
      redraw_picker()
    end
  end)
end

return M
