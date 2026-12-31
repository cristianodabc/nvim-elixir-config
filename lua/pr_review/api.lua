-- Read requests: which pull request to open, its metadata and review threads (one GraphQL query), its file patches
-- (one REST request per 100 files), a file's content at a commit, and what the Conversation, Commits and Checks views
-- load when they are first opened.
local gh = require("pr_review.gh")

local M = {}

M.PR_QUERY = [[
query($owner: String!, $name: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      id number title url state isDraft
      additions deletions changedFiles
      createdAt mergedAt closedAt authorAssociation
      mergeable mergeStateStatus reviewDecision
      author { login }
      mergedBy { login }
      baseRefName headRefName baseRefOid headRefOid
      comments { totalCount }
      labels(first: 20) { nodes { name color } }
      assignees(first: 10) { nodes { login } }
      milestone { title }
      closingIssuesReferences(first: 10) { nodes { number title } }
      latestReviews(first: 20) { nodes { state author { login } } }
      reviewRequests(first: 20) { nodes { requestedReviewer {
        __typename
        ... on User { login }
        ... on Team { slug }
      } } }
      commits(last: 1) {
        totalCount
        nodes { commit { statusCheckRollup { state contexts(first: 100) { nodes {
          __typename
          ... on CheckRun { status conclusion }
          ... on StatusContext { state }
        } } } } }
      }
      reviews(states: PENDING, first: 20) { nodes { id viewerDidAuthor } }
      reviewThreads(first: 100) {
        pageInfo { hasNextPage }
        nodes {
          id isResolved isOutdated path line startLine originalLine originalStartLine diffSide startDiffSide
          comments(first: 100) { nodes {
            id databaseId body createdAt viewerDidAuthor
            author { login }
            pullRequestReview { id state }
          } }
        }
      }
    }
  }
}
]]

-- Reads a target: "", a number ("12" or "#12"), "owner/name#12" or a pull request URL. Returns a table with `number`
-- and, when the target names it, `owner` and `name`; `current = true` for the current branch's PR; or nil and a message.
function M.parse_target(arg)
  arg = vim.trim(arg or "")
  if arg == "" then
    return { current = true }
  end
  local owner, name, number = arg:match("^https?://[^/]+/([^/]+)/([^/]+)/pull/(%d+)")
  if owner then
    return { owner = owner, name = name, number = tonumber(number) }
  end
  owner, name, number = arg:match("^([%w_.%-]+)/([%w_.%-]+)#(%d+)$")
  if owner then
    return { owner = owner, name = name, number = tonumber(number) }
  end
  number = arg:match("^#?(%d+)$")
  if number then
    return { number = tonumber(number) }
  end
  return nil, "PRReview takes a pull request number or URL, not " .. arg
end

-- Completes a parsed target with the repository of the current directory, or the PR of the current branch.
function M.resolve(target, cb)
  if target.owner then
    return vim.schedule(function()
      cb(nil, target)
    end)
  end
  if target.current then
    return gh.json({ "pr", "view", "--json", "url" }, nil, function(err, data)
      if err then
        return cb("no pull request for the current branch: " .. err)
      end
      local parsed = M.parse_target(data.url)
      if not parsed or not parsed.owner then
        return cb("could not read the pull request URL " .. tostring(data.url))
      end
      cb(nil, parsed)
    end)
  end
  gh.json({ "repo", "view", "--json", "nameWithOwner" }, nil, function(err, data)
    if err then
      return cb("no GitHub repository in the current directory: " .. err)
    end
    local owner, name = (data.nameWithOwner or ""):match("^([^/]+)/(.+)$")
    if not owner then
      return cb("could not read the repository name")
    end
    cb(nil, { owner = owner, name = name, number = target.number })
  end)
end

function M.fetch_meta(target, cb)
  gh.graphql(
    M.PR_QUERY,
    { owner = target.owner, name = target.name, number = target.number },
    function(err, data)
      if err then
        return cb(err)
      end
      local repo = data and data.repository
      if not repo or not repo.pullRequest then
        return cb(
          ("pull request %s/%s#%d not found"):format(target.owner, target.name, target.number)
        )
      end
      cb(nil, { viewer = data.viewer and data.viewer.login, pr = repo.pullRequest })
    end
  )
end

-- All changed files with their patches. `--slurp` wraps the pages in one array, so a PR under 100 files is one request.
function M.fetch_files(target, cb)
  local path = ("repos/%s/%s/pulls/%d/files?per_page=100"):format(
    target.owner,
    target.name,
    target.number
  )
  gh.json({ "api", "--paginate", "--slurp", path }, nil, function(err, pages)
    if err then
      return cb(err)
    end
    local files = {}
    for _, page in ipairs(pages or {}) do
      vim.list_extend(files, page)
    end
    cb(nil, files)
  end)
end

-- Fetches metadata and files in parallel and calls `cb(err, meta, files)` once both have answered.
function M.fetch(target, cb)
  local meta, files, failed
  local pending = 2
  local function done(err)
    if failed then
      return
    end
    if err then
      failed = true
      return cb(err)
    end
    pending = pending - 1
    if pending == 0 then
      cb(nil, meta, files)
    end
  end
  M.fetch_meta(target, function(err, data)
    meta = data
    done(err)
  end)
  M.fetch_files(target, function(err, data)
    files = data
    done(err)
  end)
end

-- The Conversation view's data, fetched when the view is first opened: the description, the comments on the pull
-- request and every submitted review with its state, summary, author association and reactions, and the timeline
-- events shown between them (labels, review requests, commits, force pushes, closed, merged ...).
M.CONVERSATION_QUERY = [[
query Conversation($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      body createdAt
      author { __typename login }
      comments(first: 100) {
        pageInfo { hasNextPage }
        nodes {
          id body createdAt lastEditedAt url viewerDidAuthor authorAssociation
          author { __typename login }
          reactionGroups { content reactors { totalCount } }
        }
      }
      reviews(first: 100) {
        pageInfo { hasNextPage }
        nodes {
          id state body submittedAt lastEditedAt url viewerDidAuthor authorAssociation
          author { __typename login }
          reactionGroups { content reactors { totalCount } }
        }
      }
      timelineItems(first: 100, itemTypes: [
        LABELED_EVENT, UNLABELED_EVENT, REVIEW_REQUESTED_EVENT, ASSIGNED_EVENT, UNASSIGNED_EVENT,
        MILESTONED_EVENT, PULL_REQUEST_COMMIT, HEAD_REF_FORCE_PUSHED_EVENT, HEAD_REF_DELETED_EVENT,
        READY_FOR_REVIEW_EVENT, CONVERT_TO_DRAFT_EVENT, CLOSED_EVENT, REOPENED_EVENT, MERGED_EVENT
      ]) {
        pageInfo { hasNextPage }
        nodes {
          __typename
          ... on LabeledEvent { createdAt actor { login } label { name color } }
          ... on UnlabeledEvent { createdAt actor { login } label { name color } }
          ... on ReviewRequestedEvent { createdAt actor { login } requestedReviewer {
            __typename
            ... on User { login }
            ... on Team { slug }
          } }
          ... on AssignedEvent { createdAt actor { login } assignee { ... on User { login } } }
          ... on UnassignedEvent { createdAt actor { login } assignee { ... on User { login } } }
          ... on MilestonedEvent { createdAt actor { login } milestoneTitle }
          ... on PullRequestCommit { commit {
            abbreviatedOid messageHeadline committedDate
            author { name user { login } }
          } }
          ... on HeadRefForcePushedEvent {
            createdAt actor { login }
            beforeCommit { abbreviatedOid } afterCommit { abbreviatedOid }
          }
          ... on HeadRefDeletedEvent { createdAt actor { login } headRefName }
          ... on ReadyForReviewEvent { createdAt actor { login } }
          ... on ConvertToDraftEvent { createdAt actor { login } }
          ... on ClosedEvent { createdAt actor { login } }
          ... on ReopenedEvent { createdAt actor { login } }
          ... on MergedEvent { createdAt actor { login } mergeRefName commit { abbreviatedOid } }
        }
      }
    }
  }
}
]]

-- The Checks view's data: every check run and status of the head commit with its details link, times and app.
M.CHECKS_QUERY = [[
query Checks($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      commits(last: 1) {
        nodes { commit { statusCheckRollup { contexts(first: 100) {
          pageInfo { hasNextPage }
          nodes {
            __typename
            ... on CheckRun {
              name status conclusion detailsUrl url startedAt completedAt
              checkSuite { app { name } workflowRun { workflow { name } } }
            }
            ... on StatusContext { context state targetUrl description createdAt }
          }
        } } } }
      }
    }
  }
}
]]

-- Calls `cb(err, pull_request_node)` for one of the lazy GraphQL queries above.
local function fetch_node(query, target, cb)
  gh.graphql(
    query,
    { owner = target.owner, name = target.name, number = target.number },
    function(err, data)
      if err then
        return cb(err)
      end
      local node = data and data.repository and data.repository.pullRequest
      if not node then
        return cb("GitHub returned no pull request")
      end
      cb(nil, node)
    end
  )
end

function M.fetch_conversation(target, cb)
  fetch_node(M.CONVERSATION_QUERY, target, cb)
end

function M.fetch_checks(target, cb)
  fetch_node(M.CHECKS_QUERY, target, cb)
end

-- The checks state of each commit of the pull request, for the check mark in the Commits view.
M.COMMIT_STATUS_QUERY = [[
query CommitStatus($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      commits(first: 100) { nodes { commit { oid statusCheckRollup { state } } } }
    }
  }
}
]]

-- `cb(err, statuses)` with the state of each commit by sha. A failure here only costs the marks, so a caller can go on.
function M.fetch_commit_status(target, cb)
  fetch_node(M.COMMIT_STATUS_QUERY, target, function(err, node)
    if err then
      return cb(err)
    end
    local out = {}
    for _, entry in ipairs(node.commits and node.commits.nodes or {}) do
      local commit = entry.commit
      if commit and commit.oid and commit.statusCheckRollup then
        out[commit.oid] = commit.statusCheckRollup.state
      end
    end
    cb(nil, out)
  end)
end

-- The pull request's commits, oldest first, as GitHub lists them (`--slurp` wraps the pages in one array).
function M.fetch_commits(target, cb)
  local path = ("repos/%s/%s/pulls/%d/commits?per_page=100"):format(
    target.owner,
    target.name,
    target.number
  )
  gh.json({ "api", "--paginate", "--slurp", path }, nil, function(err, pages)
    if err then
      return cb(err)
    end
    local commits = {}
    for _, page in ipairs(pages or {}) do
      vim.list_extend(commits, page)
    end
    cb(nil, commits)
  end)
end

-- One commit with its files and patches: `cb(err, commit, files)`. A commit of many files comes in pages, each with the
-- commit and a slice of its files.
function M.fetch_commit(target, sha, cb)
  local path = ("repos/%s/%s/commits/%s?per_page=100"):format(target.owner, target.name, sha)
  gh.json({ "api", "--paginate", "--slurp", path }, nil, function(err, pages)
    if err then
      return cb(err)
    end
    local files = {}
    for _, page in ipairs(pages or {}) do
      vim.list_extend(files, page.files or {})
    end
    cb(nil, pages and pages[1] or {}, files)
  end)
end

-- A file's raw content at a commit, as a list of lines.
function M.fetch_content(owner, name, path, ref, cb)
  local url = ("repos/%s/%s/contents/%s?ref=%s"):format(owner, name, gh.encode_path(path), ref)
  gh.run({ "api", "-H", "Accept: application/vnd.github.raw", url }, nil, function(err, out)
    if err then
      return cb(err)
    end
    local lines = vim.split(out, "\n", { plain = true })
    if lines[#lines] == "" then
      lines[#lines] = nil
    end
    cb(nil, lines)
  end)
end

return M
