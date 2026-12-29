-- The pull request list behind the main entry key: the pull requests waiting for the viewer's review, then the
-- viewer's own, across every organization and personal repository, then the other open ones in the current repository
-- when the current directory is a GitHub repository. One GraphQL search per group, run in parallel, 100 rows each.
-- To review and Yours never look at the current directory, so they answer the same from any folder; Open is only an
-- extra and never limits them. Inside each group the rows are grouped by repository: a heading per repository with its
-- count, repositories ordered by their latest update, pull requests newest first. Rows show the group,
-- owner/repo#number, author, how long ago it changed, draft and CI marks, the viewer's latest review, and the title.
-- When GitHub has more pull requests than were fetched, a notice says so.
--
-- A group's title is a plain section label and a repository's heading a quiet rule with its count, neither with a
-- chevron: they are not collapsible. The one action on a repository heading is `<cr>`, which lists that repository's
-- open pull requests, and the picker title says so.
--
-- Both pickers (the list and the owner choice) open on the list, so j and k move, and `/` moves to the filter.
-- Keys in the picker: `<c-o>` narrows the list to one owner (or back to all, the title names the owner) and the next
-- list opens narrowed the same way, saying so on one line when that owner has no pull requests; `<c-l>`, or
-- `<cr>` on a repository heading, lists that repository's open pull requests. A heading is never opened as a pull
-- request. A pull request picked from inside a review takes that review's place. `rows` and `format` are pure, so checks feed them fixture JSON with a pinned clock.
local gh = require("pr_review.gh")
local hl = require("pr_review.hl")
local icons = require("pr_review.icons")

local M = {}

M.LIMIT = 100
M.ENTER = "Type a pull request number or URL…"
M.OWNERS = "Narrow to one owner…"
M.ALL_OWNERS = "All owners"
M.PROMPT = "Review a pull request"
M.PROMPT_HINT = "  ·  enter on a repo line: list its open PRs"
-- Where a picker opens: on the list, so j and k move and `/` goes to the filter, as in the notifications popup.
M.FOCUS = "list"

M.SEARCH = [[
query($q: String!, $first: Int!) {
  search(query: $q, type: ISSUE, first: $first) {
    issueCount
    nodes { ... on PullRequest {
      number title url isDraft createdAt updatedAt
      author { login }
      repository { nameWithOwner }
      viewerLatestReview { state }
      labels(first: 5) { nodes { name color } }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    } }
  }
}
]]

M.GROUPS = {
  {
    id = "review",
    label = "To review",
    query = "is:pr is:open draft:false review-requested:@me archived:false sort:updated-desc",
  },
  {
    id = "mine",
    label = "Yours",
    query = "is:pr is:open author:@me archived:false sort:updated-desc",
  },
  {
    id = "repo",
    label = "Open",
    query = "is:pr is:open archived:false sort:updated-desc",
    repo = true,
  },
}

-- The search of one repository's open pull requests: { id, label, q }.
function M.repo_query(repo)
  for _, group in ipairs(M.GROUPS) do
    if group.repo then
      return { id = group.id, label = group.label, q = group.query .. " repo:" .. repo }
    end
  end
end

-- The searches to run: { id, label, q }. `scope` is { repo } (nil outside a GitHub repository); `only` keeps one
-- group. Only the repository group is scoped, so To review and Yours never depend on the current directory.
function M.queries(scope, only)
  local out = {}
  for _, group in ipairs(M.GROUPS) do
    if not (only and group.id ~= only) then
      if group.repo then
        if scope.repo then
          out[#out + 1] = M.repo_query(scope.repo)
        end
      else
        out[#out + 1] = { id = group.id, label = group.label, q = group.query }
      end
    end
  end
  return out
end

-- Seconds since the epoch for an ISO 8601 UTC time such as 2026-01-02T03:04:05Z.
function M.epoch(iso)
  local y, mo, d, h, mi, s = (iso or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then
    return nil
  end
  y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
  -- Days from the civil date (Howard Hinnant's algorithm), so the local time zone plays no part.
  y = mo <= 2 and y - 1 or y
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (mo + (mo > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

function M.ago(iso, now)
  local t = M.epoch(iso)
  if not t then
    return "?"
  end
  local secs = math.max(now - t, 0)
  if secs < 3600 then
    return ("%dm ago"):format(math.floor(secs / 60))
  elseif secs < 86400 then
    return ("%dh ago"):format(math.floor(secs / 3600))
  elseif secs < 86400 * 60 then
    return ("%dd ago"):format(math.floor(secs / 86400))
  end
  return ("%dmo ago"):format(math.floor(secs / (86400 * 30)))
end

local CI = {
  SUCCESS = { "ok", "PRReviewOk" },
  FAILURE = { "fail", "PRReviewFail" },
  ERROR = { "fail", "PRReviewFail" },
  PENDING = { "wait", "PRReviewWait" },
  EXPECTED = { "wait", "PRReviewWait" },
}

local REVIEWED = {
  APPROVED = { "you approved", "PRReviewOk" },
  CHANGES_REQUESTED = { "you requested changes", "PRReviewFail" },
  COMMENTED = { "you commented", "PRReviewMeta" },
  DISMISSED = { "your review was dismissed", "PRReviewMeta" },
  PENDING = { "your review is pending", "PRReviewWait" },
}

local function ci_state(node)
  local commit = node.commits and node.commits.nodes and node.commits.nodes[1]
  local rollup = commit and commit.commit and commit.commit.statusCheckRollup
  return rollup and rollup.state
end

M.LABELS = 3

-- One pull request row as GitHub's list shows it, indented under its repository: the state icon, the title, the
-- labels in their own color, then `owner/repo#number opened 3d ago by author` and the draft, check and review marks.
-- `chunks` carry the colors for pickers that draw them (text only, never a background); `text` is the same line for
-- the rest. The owner/repo#number stays in every row, so the picker's filter finds a repository by name.
local function row_for(query, node, owner, name, now)
  local chunks = {}
  local function add(text, group)
    chunks[#chunks + 1] = { text, group or "PRReviewMeta" }
  end
  local draft = node.isDraft == true
  add("    ")
  add(
    icons.get(draft and "draft" or "open") .. " ",
    draft and "PRReviewStateDraft" or "PRReviewStateOpen"
  )
  add(("#%d "):format(node.number))
  add(node.title or "", "PRReviewTitle")
  local shown = 0
  for _, label in ipairs(node.labels and node.labels.nodes or {}) do
    if shown < M.LABELS and label.name then
      shown = shown + 1
      add(shown == 1 and "  " or " ")
      add(label.name, hl.label_group(label.color or ""))
    end
  end
  add(
    ("  %s/%s#%d opened %s by %s"):format(
      owner or "?",
      name or "?",
      node.number,
      M.ago(node.createdAt or node.updatedAt, now),
      node.author and node.author.login or "ghost"
    )
  )
  if draft then
    add(" · draft")
  end
  local ci = CI[ci_state(node) or ""]
  if ci then
    add(" · CI ")
    add(icons.get(ci[1]), ci[2])
  end
  local review = node.viewerLatestReview and REVIEWED[node.viewerLatestReview.state]
  if review then
    add(" · ")
    add(review[1], review[2])
  end
  local text = {}
  for _, chunk in ipairs(chunks) do
    text[#text + 1] = chunk[1]
  end
  return {
    group = query.id,
    owner = owner,
    name = name,
    number = node.number,
    url = node.url,
    text = table.concat(text),
    chunks = chunks,
  }
end

-- Builds the rows from the search results ({ [group id] = search nodes }) in group order, each pull request once.
-- Inside a group the pull requests sit under a heading per repository, repositories ordered by their latest update and
-- pull requests newest first. `owner` keeps only that owner's pull requests, and with none of them the only row is a
-- heading that says so.
-- A pull request row: { group, owner, name, number, url, text }.
-- A repository heading row: { heading = true, group, owner, name, count, text }; it is never a pull request.
-- A group title row, once per group: { heading = true, title = true, group, text }; it has no owner and does nothing.
function M.rows(queries, results, now, owner)
  local rows, seen = {}, {}
  for _, query in ipairs(queries) do
    local repos, order = {}, {}
    for index, node in ipairs(results[query.id] or {}) do
      if node.url and not seen[node.url] then
        seen[node.url] = true
        local o, name = (node.repository and node.repository.nameWithOwner or ""):match(
          "^([^/]+)/(.+)$"
        )
        if not owner or o == owner then
          local key = o and (o .. "/" .. name) or "?"
          local repo = repos[key]
          if not repo then
            repo = { owner = o, name = name, key = key, items = {}, newest = -1, first = index }
            repos[key] = repo
            order[#order + 1] = repo
          end
          local time = M.epoch(node.updatedAt) or 0
          repo.newest = math.max(repo.newest, time)
          repo.items[#repo.items + 1] = {
            time = time,
            index = index,
            row = row_for(query, node, o, name, now),
          }
        end
      end
    end
    table.sort(order, function(a, b)
      if a.newest ~= b.newest then
        return a.newest > b.newest
      end
      return a.first < b.first
    end)
    local titled = false
    for _, repo in ipairs(order) do
      table.sort(repo.items, function(a, b)
        if a.time ~= b.time then
          return a.time > b.time
        end
        return a.index < b.index
      end)
      if not titled then
        titled = true
        rows[#rows + 1] = { heading = true, title = true, group = query.id, text = query.label }
      end
      rows[#rows + 1] = {
        heading = true,
        group = query.id,
        owner = repo.owner,
        name = repo.name,
        count = #repo.items,
        text = ("  ── %s · %d ──"):format(repo.key, #repo.items),
      }
      for _, item in ipairs(repo.items) do
        rows[#rows + 1] = item.row
      end
    end
  end
  if owner and #rows == 0 then
    local text = "No pull requests for owner %s  ·  <c-o> and %s clears the filter"
    rows[1] = { heading = true, text = text:format(owner, M.ALL_OWNERS) }
  end
  return rows
end

-- The owners present in the results, by name, each with its number of pull requests: { { owner, count } }.
-- `narrowed`, the owner the list is narrowed to, is listed with a count of 0 when the results have none of theirs.
function M.owners(queries, results, narrowed)
  local counts, out = {}, {}
  if narrowed then
    counts[narrowed] = { owner = narrowed, count = 0 }
    out[1] = counts[narrowed]
  end
  for _, row in ipairs(M.rows(queries, results, 0)) do
    if not row.heading and row.owner then
      if not counts[row.owner] then
        counts[row.owner] = { owner = row.owner, count = 0 }
        out[#out + 1] = counts[row.owner]
      end
      counts[row.owner].count = counts[row.owner].count + 1
    end
  end
  table.sort(out, function(a, b)
    return a.owner:lower() < b.owner:lower()
  end)
  return out
end

-- One line per group for which GitHub has more pull requests than were fetched; `totals` holds each search's issueCount.
function M.limit_notes(queries, results, totals)
  local out = {}
  for _, query in ipairs(queries) do
    local got, total = #(results[query.id] or {}), totals[query.id]
    if total and total > got then
      out[#out + 1] = ("%s: showing the %d most recently updated of %d pull requests"):format(
        query.label,
        got,
        total
      )
    end
  end
  return out
end

-- The owner the list is narrowed to is kept in this file, so the next list opens narrowed the same way.
function M.owner_file()
  return vim.fn.stdpath("state") .. "/pr_review_owner"
end

-- The saved owner, or nil when none is saved or the file cannot be read.
function M.saved_owner()
  local ok, lines = pcall(vim.fn.readfile, M.owner_file())
  local owner = ok and lines[1] or ""
  return owner ~= "" and owner or nil
end

-- Saves the owner, or forgets it with nil. Failing to write is not worth interrupting the picker for.
function M.save_owner(owner)
  if owner then
    pcall(vim.fn.writefile, { owner }, M.owner_file())
  else
    pcall(vim.fn.delete, M.owner_file())
  end
end

-- The picker title: the prompt, then the owner the list is narrowed to.
function M.title(view)
  return view.owner and ("%s · owner %s"):format(view.prompt, view.owner) or view.prompt
end

-- The repository of the current directory as { repo }, or {} when there is none or it is not on GitHub.
local function scope(cb)
  gh.json({ "repo", "view", "--json", "nameWithOwner" }, nil, function(err, data)
    local name = not err and data and data.nameWithOwner
    cb(name and name:match("^[^/]+/.+$") and { repo = name } or {})
  end)
end

-- Runs the searches in parallel and calls `cb(results, errors, totals)` when all have answered. `totals` holds each
-- search's issueCount.
function M.search(queries, cb)
  local results, errors, totals, left = {}, {}, {}, #queries
  if left == 0 then
    return vim.schedule(function()
      cb(results, errors, totals)
    end)
  end
  for _, query in ipairs(queries) do
    gh.graphql(M.SEARCH, { q = query.q, first = M.LIMIT }, function(err, data)
      if err then
        errors[#errors + 1] = query.label .. ": " .. err
      else
        results[query.id] = data and data.search and data.search.nodes or {}
        totals[query.id] = data and data.search and data.search.issueCount
      end
      left = left - 1
      if left == 0 then
        cb(results, errors, totals)
      end
    end)
  end
end

-- `M.now` is the clock; checks pin it.
M.now = os.time

-- Shows the failed searches and the more-than-limit notices.
local function notify_outcome(queries, results, errors, totals)
  if #errors > 0 then
    vim.notify("PR review: " .. table.concat(errors, "\n"), vim.log.levels.WARN)
  end
  local notes = M.limit_notes(queries, results, totals)
  if #notes > 0 then
    vim.notify("PR review: " .. table.concat(notes, "\n"), vim.log.levels.WARN)
  end
end

local show

-- Lists the open pull requests of one repository.
function M.browse(repo)
  vim.notify("PR review: loading pull requests in " .. repo .. "…", vim.log.levels.INFO)
  local queries = { M.repo_query(repo) }
  M.search(queries, function(results, errors, totals)
    notify_outcome(queries, results, errors, totals)
    show({
      prompt = "Open pull requests in " .. repo,
      queries = queries,
      results = results,
    })
  end)
end

-- Asks for the owner to narrow the list to, or for all owners, then shows the list again.
function M.pick_owner(view)
  local items = { { text = M.ALL_OWNERS } }
  for _, entry in ipairs(M.owners(view.queries, view.results, view.owner)) do
    items[#items + 1] = { owner = entry.owner, text = ("%s (%d)"):format(entry.owner, entry.count) }
  end
  vim.ui.select(items, {
    prompt = "Narrow to one owner",
    format_item = function(item)
      return item.text
    end,
    snacks = { focus = M.FOCUS },
  }, function(item)
    -- Cancelling keeps the current narrowing; "All owners" clears it.
    local next_view = {}
    for k, v in pairs(view) do
      next_view[k] = v
    end
    if item then
      next_view.owner = item.owner
      if view.remember_owner then
        M.save_owner(item.owner)
      end
    end
    show(next_view)
  end)
end

-- A row as the picker shows it: the colored chunks for pickers that draw them, the plain text for the rest.
local function format_row(row, supports_chunks)
  if supports_chunks then
    if row.heading then
      return { { row.text, row.title and "Title" or "PRReviewMeta" } }
    elseif row.chunks then
      return row.chunks
    end
  end
  return row.text
end

-- The picker options, for pickers that take them (snacks): the owner narrowing and a repository's open pull requests,
-- and the rows drawn without the position number vim.ui.select gives every row of any picker. The numbers also counted
-- the group titles and repository headings, so they pointed at nothing; typing a digit must not filter on them either.
local function picker_options(view, rows)
  local function leave(picker, fn)
    picker:close()
    vim.schedule(fn)
  end
  local keys = {
    ["<c-o>"] = { "pr_owner", mode = { "i", "n" }, desc = "owner" },
    ["<c-l>"] = { "pr_repo", mode = { "i", "n" }, desc = "repo's pull requests" },
  }
  return {
    focus = M.FOCUS,
    finder = function()
      local items = {}
      for idx, row in ipairs(rows) do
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
    actions = {
      pr_owner = function(picker)
        leave(picker, function()
          M.pick_owner(view)
        end)
      end,
      pr_repo = function(picker, item)
        local row = item and (item.item or item)
        if row and row.owner and row.name then
          leave(picker, function()
            M.browse(row.owner .. "/" .. row.name)
          end)
        end
      end,
    },
    win = {
      input = { keys = keys, footer_keys = { "<c-o>", "<c-l>" } },
      list = { keys = keys },
    },
  }
end

-- Shows a list: view = { prompt, queries, results, owner? } and opens the picked pull request.
function show(view)
  local rows = M.rows(view.queries, view.results, M.now(), view.owner)
  if #M.owners(view.queries, view.results) > 1 or view.owner then
    rows[#rows + 1] = { text = M.OWNERS, owners = true }
  end
  rows[#rows + 1] = { text = M.ENTER, enter = true }
  vim.ui.select(rows, {
    prompt = M.title(view) .. M.PROMPT_HINT,
    format_item = format_row,
    snacks = picker_options(view, rows),
  }, function(row)
    if not row then
      return
    end
    -- A pick from inside a review takes that review's place.
    local opts = { replace = require("pr_review.view").current() }
    if row.enter then
      return require("pr_review").prompt(opts)
    elseif row.owners then
      return M.pick_owner(view)
    elseif row.heading then
      return row.owner and M.browse(row.owner .. "/" .. row.name)
    end
    require("pr_review").open(("%s/%s#%d"):format(row.owner, row.name, row.number), nil, opts)
  end)
end

-- Shows the list and opens the picked pull request. `opts.only = "review"` shows only those waiting for the viewer.
-- To review and Yours are searched at once with the current repository lookup, so the lookup never delays or limits them.
function M.pick(opts)
  opts = opts or {}
  vim.notify("PR review: loading pull requests…", vim.log.levels.INFO)
  local want_repo = not opts.only or opts.only == "repo"
  local where, parts, left = {}, {}, want_repo and 2 or 1
  local function finished()
    left = left - 1
    if left > 0 then
      return
    end
    local queries = M.queries(where, opts.only)
    local results, errors, totals = {}, {}, {}
    for i = 1, 2 do
      local part = parts[i]
      if part then
        results = vim.tbl_extend("force", results, part.results)
        vim.list_extend(errors, part.errors)
        totals = vim.tbl_extend("force", totals, part.totals)
      end
    end
    notify_outcome(queries, results, errors, totals)
    show({
      prompt = opts.only == "review" and "Pull requests waiting for your review" or M.PROMPT,
      queries = queries,
      results = results,
      totals = totals,
      owner = M.saved_owner(),
      remember_owner = true,
    })
  end
  M.search(M.queries({}, opts.only), function(results, errors, totals)
    parts[1] = { results = results, errors = errors, totals = totals }
    finished()
  end)
  if want_repo then
    scope(function(found)
      where = found
      M.search(M.queries(found, "repo"), function(results, errors, totals)
        parts[2] = { results = results, errors = errors, totals = totals }
        finished()
      end)
    end)
  end
end

return M
