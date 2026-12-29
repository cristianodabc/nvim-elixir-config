-- Turns the GitHub responses into the review model: the PR, its files in tree order with parsed hunks, and its review
-- threads. Pure functions, so checks feed them fixture JSON.
local diff = require("pr_review.diff")

local M = {}

local STATUS = {
  added = "A",
  removed = "D",
  renamed = "R",
  copied = "C",
  modified = "M",
  changed = "M",
  unchanged = "M",
}

local PASSED = { SUCCESS = true, NEUTRAL = true, SKIPPED = true }
local FAILED = {
  FAILURE = true,
  ERROR = true,
  CANCELLED = true,
  TIMED_OUT = true,
  ACTION_REQUIRED = true,
  STARTUP_FAILURE = true,
}

local function nodes(connection)
  return connection and connection.nodes or {}
end

-- Counts check runs and status contexts as passed, failed or pending.
function M.checks(pr)
  local counts = { passed = 0, failed = 0, pending = 0 }
  local commit = nodes(pr.commits)[1]
  local rollup = commit and commit.commit and commit.commit.statusCheckRollup
  for _, ctx in ipairs(rollup and nodes(rollup.contexts) or {}) do
    local result = ctx.conclusion or ctx.state
    if ctx.__typename == "CheckRun" and ctx.status ~= "COMPLETED" then
      result = nil
    end
    if result and PASSED[result] then
      counts.passed = counts.passed + 1
    elseif result and FAILED[result] then
      counts.failed = counts.failed + 1
    else
      counts.pending = counts.pending + 1
    end
  end
  counts.total = counts.passed + counts.failed + counts.pending
  return counts
end

-- The people and teams whose review is requested, as names: a team is "team slug".
function M.reviewers(pr)
  local out = {}
  for _, node in ipairs(nodes(pr.reviewRequests)) do
    local who = node.requestedReviewer
    if who and who.login then
      out[#out + 1] = who.login
    elseif who and who.slug then
      out[#out + 1] = "team " .. who.slug
    end
  end
  return out
end

-- The labels as { name, color } with the color as GitHub gives it ("d73a4a").
function M.labels(pr)
  local out = {}
  for _, label in ipairs(nodes(pr.labels)) do
    out[#out + 1] = { name = label.name, color = label.color }
  end
  return out
end

function M.assignees(pr)
  local out = {}
  for _, user in ipairs(nodes(pr.assignees)) do
    out[#out + 1] = user.login
  end
  return out
end

-- The issues this pull request closes when it merges, as { number, title }.
function M.linked(pr)
  local out = {}
  for _, issue in ipairs(nodes(pr.closingIssuesReferences)) do
    out[#out + 1] = { number = issue.number, title = issue.title or "" }
  end
  return out
end

-- Each reviewer with the state of their latest review (APPROVED, CHANGES_REQUESTED, COMMENTED or DISMISSED), then the
-- people and teams whose review is requested as PENDING; a person asked again counts as pending, as on GitHub.
-- Returns a list of { name, state }.
function M.review_states(pr)
  local out, at = {}, {}
  for _, review in ipairs(nodes(pr.latestReviews)) do
    local name = review.author and review.author.login
    if name and not at[name] then
      out[#out + 1] = { name = name, state = review.state }
      at[name] = #out
    end
  end
  for _, name in ipairs(M.reviewers(pr)) do
    if at[name] then
      out[at[name]].state = "PENDING"
    else
      out[#out + 1] = { name = name, state = "PENDING" }
      at[name] = #out
    end
  end
  return out
end

function M.checks_text(counts)
  if counts.total == 0 then
    return "no checks"
  end
  local parts = {}
  for _, key in ipairs({ "passed", "failed", "pending" }) do
    if counts[key] > 0 then
      parts[#parts + 1] = ("%d %s"):format(counts[key], key)
    end
  end
  return "checks: " .. table.concat(parts, ", ")
end

local function split_path(path)
  local dir, base = path:match("^(.*)/([^/]+)$")
  if not dir then
    return "", path
  end
  return dir, base
end

-- Why a file has no patch: binary, renamed without changes, or a diff GitHub omits for size.
local function note_for(file)
  if file.patch and file.patch ~= "" then
    return nil
  end
  local changes = (file.additions or 0) + (file.deletions or 0)
  if changes > 0 then
    return "omitted"
  end
  if file.status == "renamed" or file.status == "copied" then
    return "renamed"
  end
  return "binary"
end

function M.file(raw)
  local dir, base = split_path(raw.filename)
  return {
    path = raw.filename,
    old_path = raw.previous_filename,
    dir = dir,
    base = base,
    status = STATUS[raw.status] or "M",
    additions = raw.additions or 0,
    deletions = raw.deletions or 0,
    hunks = diff.parse(raw.patch),
    note = note_for(raw),
  }
end

-- Files ordered the way the tree shows them: by folder, then by name, so the diff buffer follows the tree.
function M.sort_files(files)
  table.sort(files, function(a, b)
    if a.dir ~= b.dir then
      return a.dir < b.dir
    end
    return a.base < b.base
  end)
  return files
end

-- Groups files by folder for the tree: { { dir = "lib/x", files = { index, ... } }, ... } in file order.
function M.group(files)
  local groups, by_dir = {}, {}
  for i, file in ipairs(files) do
    local group = by_dir[file.dir]
    if not group then
      group = { dir = file.dir, files = {} }
      by_dir[file.dir] = group
      groups[#groups + 1] = group
    end
    group.files[#group.files + 1] = i
  end
  return groups
end

-- Comment text as shown: HTML comments (invisible on GitHub, common in bot comments) and leading blank lines removed.
-- `<details>` blocks, which GitHub shows folded and which nest, become one "[details hidden]" line each, and `<picture>`
-- icons are dropped.
local function fold_details(text)
  local out, depth, pos = {}, 0, 1
  while true do
    local s, e, closing = text:find("<(/?)details[^>]*>", pos)
    if not s then
      break
    end
    if depth == 0 then
      out[#out + 1] = text:sub(pos, s - 1)
    end
    if closing == "" then
      depth = depth + 1
    elseif depth > 0 then
      depth = depth - 1
      if depth == 0 then
        out[#out + 1] = "[details hidden]"
      end
    end
    pos = e + 1
  end
  if depth == 0 then
    out[#out + 1] = text:sub(pos)
  end
  return table.concat(out)
end

function M.display_text(body)
  local text = (body or "")
    :gsub("<!%-%-.-%-%->", "")
    :gsub("\r", "")
    :gsub("<picture>.-</picture>%s*", "")
  text = fold_details(text):gsub("\n\n\n+", "\n\n")
  return (text:gsub("^%s*\n", ""):gsub("%s+$", ""))
end

function M.thread(raw)
  local comments = {}
  local all_pending, any_pending = true, false
  for _, c in ipairs(nodes(raw.comments)) do
    local review = c.pullRequestReview
    local pending = review ~= nil and review.state == "PENDING"
    all_pending = all_pending and pending
    any_pending = any_pending or pending
    comments[#comments + 1] = {
      id = c.id,
      database_id = c.databaseId,
      author = c.author and c.author.login or "ghost",
      body = c.body or "",
      text = M.display_text(c.body),
      mine = c.viewerDidAuthor == true,
      pending = pending,
      created_at = c.createdAt,
      review_state = review and review.state or nil,
      review_id = review and review.id or nil,
    }
  end
  return {
    id = raw.id,
    path = raw.path,
    line = raw.line,
    start_line = raw.startLine,
    original_line = raw.originalLine,
    side = raw.diffSide or "RIGHT",
    resolved = raw.isResolved == true,
    outdated = raw.isOutdated == true or raw.line == nil,
    pending = #comments > 0 and all_pending,
    any_pending = any_pending,
    comments = comments,
  }
end

-- Builds the model from the GraphQL metadata and REST files. `target` carries owner, name and number.
function M.build(target, meta, raw_files)
  local pr = meta.pr
  local state = pr.state
  if pr.isDraft and state == "OPEN" then
    state = "DRAFT"
  end
  local pending_review
  for _, review in ipairs(nodes(pr.reviews)) do
    if review.viewerDidAuthor then
      pending_review = review.id
      break
    end
  end
  local files = {}
  for _, raw in ipairs(raw_files or {}) do
    files[#files + 1] = M.file(raw)
  end
  M.sort_files(files)
  local threads = {}
  local review_comments = 0
  for _, raw in ipairs(nodes(pr.reviewThreads)) do
    local thread = M.thread(raw)
    threads[#threads + 1] = thread
    for _, comment in ipairs(thread.comments) do
      if not comment.pending then
        review_comments = review_comments + 1
      end
    end
  end
  local issue_comments = pr.comments and pr.comments.totalCount or 0
  return {
    reviewers = M.reviewers(pr),
    owner = target.owner,
    name = target.name,
    number = pr.number or target.number,
    id = pr.id,
    title = pr.title or "",
    url = pr.url,
    state = state,
    author = pr.author and pr.author.login or "ghost",
    additions = pr.additions,
    deletions = pr.deletions,
    changed_files = pr.changedFiles,
    created_at = pr.createdAt,
    merged_at = pr.mergedAt,
    closed_at = pr.closedAt,
    merged_by = pr.mergedBy and pr.mergedBy.login,
    association = pr.authorAssociation,
    mergeable = pr.mergeable,
    merge_state = pr.mergeStateStatus,
    review_decision = pr.reviewDecision,
    labels = M.labels(pr),
    assignees = M.assignees(pr),
    milestone = pr.milestone and pr.milestone.title or nil,
    linked = M.linked(pr),
    review_states = M.review_states(pr),
    viewer = meta.viewer,
    head_sha = pr.headRefOid,
    base_sha = pr.baseRefOid,
    head_ref = pr.headRefName,
    base_ref = pr.baseRefName,
    checks = M.checks(pr),
    commit_count = pr.commits and pr.commits.totalCount,
    conversation_count = issue_comments + review_comments,
    pending_review = pending_review,
    threads_truncated = pr.reviewThreads
      and pr.reviewThreads.pageInfo
      and pr.reviewThreads.pageInfo.hasNextPage,
    files = files,
    groups = M.group(files),
    threads = threads,
  }
end

return M
