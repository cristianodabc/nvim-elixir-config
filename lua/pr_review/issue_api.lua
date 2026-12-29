-- The issue screen's GitHub requests, through `gh` like the rest of the plugin: the list (one GraphQL search of the
-- repository's issues with the filters as qualifiers), one issue with its comments and timeline, the live state the
-- actions decide from, the repository's milestones, and the requests that change an issue. `build` is pure: it turns an
-- action into a request table (pr_api's shape: REST or GraphQL), so checks read the exact request; `send` is pr_api's.
local gh = require("pr_review.gh")
local pr_api = require("pr_review.pr_api")

local M = {}

M.LIMIT = 100

M.LIST_QUERY = [[
query IssueList($q: String!, $first: Int!) {
  search(query: $q, type: ISSUE, first: $first) {
    issueCount
    nodes { ... on Issue {
      number title url state stateReason createdAt updatedAt
      author { login }
      labels(first: 10) { nodes { name color } }
      assignees(first: 5) { nodes { login } }
      comments { totalCount }
    } }
  }
}
]]

local ACTOR = "createdAt actor { login }"

M.ISSUE_QUERY = ([[
query Issue($owner: String!, $name: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $name) {
    issueOrPullRequest(number: $number) {
      __typename
      ... on Issue {
        id number title url state stateReason body createdAt lastEditedAt authorAssociation
        author { login }
        labels(first: 50) { nodes { name color } }
        assignees(first: 20) { nodes { login } }
        milestone { number title }
        reactionGroups { content reactors { totalCount } }
        comments(first: 100) {
          totalCount
          pageInfo { hasNextPage }
          nodes {
            id body createdAt lastEditedAt url viewerDidAuthor authorAssociation
            author { login }
            reactionGroups { content reactors { totalCount } }
          }
        }
        timelineItems(first: 100, itemTypes: [
          LABELED_EVENT, UNLABELED_EVENT, ASSIGNED_EVENT, UNASSIGNED_EVENT, MILESTONED_EVENT, DEMILESTONED_EVENT,
          RENAMED_TITLE_EVENT, CLOSED_EVENT, REOPENED_EVENT, CROSS_REFERENCED_EVENT
        ]) {
          pageInfo { hasNextPage }
          nodes {
            __typename
            ... on LabeledEvent { %s label { name color } }
            ... on UnlabeledEvent { %s label { name color } }
            ... on AssignedEvent { %s assignee { ... on User { login } } }
            ... on UnassignedEvent { %s assignee { ... on User { login } } }
            ... on MilestonedEvent { %s milestoneTitle }
            ... on DemilestonedEvent { %s milestoneTitle }
            ... on RenamedTitleEvent { %s previousTitle currentTitle }
            ... on ClosedEvent { %s stateReason }
            ... on ReopenedEvent { %s }
            ... on CrossReferencedEvent { %s source {
              __typename
              ... on Issue { number title repository { nameWithOwner } }
              ... on PullRequest { number title repository { nameWithOwner } }
            } }
          }
        }
      }
    }
  }
}
]]):gsub("%%s", ACTOR)

-- The state read when an action starts, so no decision rests on what was drawn earlier.
M.STATE_QUERY = [[
query IssueActions($owner: String!, $name: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $name) {
    name
    owner { __typename login }
    issue(number: $number) {
      id number title body url state stateReason
      author { login }
      labels(first: 50) { nodes { name } }
      assignees(first: 20) { nodes { login } }
      milestone { number title }
    }
  }
}
]]

-- A label name as a search qualifier value: quoted when it has a space or a quote of its own.
local function quoted(value)
  if value:find('[%s"]') then
    return '"' .. value:gsub('"', '\\"') .. '"'
  end
  return value
end

-- The search for the list: the repository's issues in the filter's state, with its label, assignee, author and text,
-- newest first as GitHub lists them. `filters` is { state = "open"|"closed"|"all", label, assignee, author, text };
-- assignee "none" is `no:assignee`.
function M.search_query(repo, filters)
  local parts = { ("repo:%s/%s"):format(repo.owner, repo.name), "is:issue" }
  if filters.state == "open" or filters.state == "closed" then
    parts[#parts + 1] = "is:" .. filters.state
  end
  if filters.label then
    parts[#parts + 1] = "label:" .. quoted(filters.label)
  end
  if filters.assignee == "none" then
    parts[#parts + 1] = "no:assignee"
  elseif filters.assignee then
    parts[#parts + 1] = "assignee:" .. filters.assignee
  end
  if filters.author then
    parts[#parts + 1] = "author:" .. filters.author
  end
  if filters.text and vim.trim(filters.text) ~= "" then
    parts[#parts + 1] = vim.trim(filters.text)
  end
  parts[#parts + 1] = "sort:created-desc"
  return table.concat(parts, " ")
end

-- The list: `cb(err, { issues = search nodes, total })`.
function M.fetch_list(repo, filters, cb)
  gh.graphql(
    M.LIST_QUERY,
    { q = M.search_query(repo, filters), first = M.LIMIT },
    function(err, data)
      if err then
        return cb(err)
      end
      local search = data and data.search or {}
      local issues = {}
      for _, node in ipairs(search.nodes or {}) do
        if node.number then
          issues[#issues + 1] = node
        end
      end
      cb(nil, { issues = issues, total = search.issueCount or #issues })
    end
  )
end

-- One issue: `cb(err, node, viewer)`, where `node.__typename` says whether the number is an issue or a pull request.
function M.fetch_issue(ref, cb)
  gh.graphql(
    M.ISSUE_QUERY,
    { owner = ref.owner, name = ref.name, number = ref.number },
    function(err, data)
      if err then
        return cb(err)
      end
      local node = data and data.repository and data.repository.issueOrPullRequest
      if not node then
        return cb(("%s/%s#%d not found"):format(ref.owner, ref.name, ref.number))
      end
      cb(nil, node, data.viewer and data.viewer.login)
    end
  )
end

-- The live state of the issue: `cb(err, data)` with the GraphQL `data` (pr_review.issue_state normalizes it).
function M.fetch_state(ref, cb)
  gh.graphql(
    M.STATE_QUERY,
    { owner = ref.owner, name = ref.name, number = ref.number },
    function(err, data)
      if err then
        return cb(err)
      end
      cb(nil, data)
    end
  )
end

-- The repository's open milestones: `cb(err, { { number, title } })`.
function M.fetch_milestones(state, cb)
  pr_api.fetch_list(
    ("repos/%s/%s/milestones?state=open&per_page=100"):format(state.owner, state.name),
    function(err, items)
      if err then
        return cb(err)
      end
      local out = {}
      for _, item in ipairs(items) do
        out[#out + 1] = { number = item.number, title = item.title }
      end
      cb(nil, out)
    end
  )
end

-- The repository of the current directory: `cb(err, { owner, name })`.
function M.current_repo(cb)
  gh.json({ "repo", "view", "--json", "nameWithOwner" }, nil, function(err, data)
    if err then
      return cb("no GitHub repository in the current directory: " .. err)
    end
    local owner, name = (data and data.nameWithOwner or ""):match("^([^/]+)/(.+)$")
    if not owner then
      return cb("could not read the repository name")
    end
    cb(nil, { owner = owner, name = name })
  end)
end

M.ADD_COMMENT = require("pr_review.review").ADD_PR_COMMENT

local function issue_path(state)
  return ("repos/%s/%s/issues/%d"):format(state.owner, state.name, state.number)
end

local function patch(state, body)
  return { kind = "rest", method = "PATCH", path = issue_path(state), body = body }
end

-- The request of an action. `arg` is what the action was given: the comment text, the close reason ("completed" or
-- "not_planned"), the new title or description, labels or people (as pr_api takes them), or a milestone
-- ({ number, title }, or false to clear it).
function M.build(state, id, arg)
  if id == "comment" then
    return {
      kind = "graphql",
      query = M.ADD_COMMENT,
      variables = { input = { subjectId = state.id, body = arg } },
    }
  elseif id == "close" then
    return patch(state, { state = "closed", state_reason = arg })
  elseif id == "reopen" then
    return patch(state, { state = "open" })
  elseif id == "title" then
    return patch(state, { title = arg })
  elseif id == "description" then
    return patch(state, { body = arg })
  elseif id == "milestone" then
    return patch(state, { milestone = arg and arg.number or vim.NIL })
  end
  -- Labels and assignees take the same issue requests for an issue as for a pull request.
  return pr_api.build(state, id, arg)
end

M.send = pr_api.send

return M
