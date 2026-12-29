-- The requests that change the pull request, and the reads that feed them: the live state the actions menu decides
-- from, and the lists it picks from (collaborators, organization teams, labels, assignable people). `build` is pure: it
-- turns an action into a request table, either REST ({ kind = "rest", method, path, body }) or GraphQL ({ kind =
-- "graphql", query, variables }), so checks can read the exact request. `send` runs one through `gh`.
local gh = require("pr_review.gh")
local pr_state = require("pr_review.pr_state")

local M = {}

-- The state read when the menu opens, so no decision rests on what was loaded earlier.
M.STATE_QUERY = [[
query PRActions($owner: String!, $name: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $name) {
    name
    mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed autoMergeAllowed
    owner { __typename login }
    pullRequest(number: $number) {
      id number title body url state isDraft
      author { login }
      baseRefName headRefName headRefOid
      mergeable mergeStateStatus reviewDecision isInMergeQueue
      autoMergeRequest { mergeMethod enabledBy { login } }
      reviewRequests(first: 50) { nodes { requestedReviewer {
        __typename
        ... on User { login }
        ... on Team { slug }
      } } }
      latestOpinionatedReviews(first: 50, writersOnly: true) { nodes { state author { login } } }
      labels(first: 50) { nodes { name } }
      assignees(first: 20) { nodes { login } }
      commits(last: 1) {
        nodes { commit { statusCheckRollup { state contexts(first: 100) { nodes {
          __typename
          ... on CheckRun { status conclusion }
          ... on StatusContext { state }
        } } } } }
      }
    }
  }
}
]]

M.READY = [[
mutation($input: MarkPullRequestReadyForReviewInput!) {
  markPullRequestReadyForReview(input: $input) { pullRequest { id isDraft } }
}
]]

M.DRAFT = [[
mutation($input: ConvertPullRequestToDraftInput!) {
  convertPullRequestToDraft(input: $input) { pullRequest { id isDraft } }
}
]]

M.ENABLE_AUTO_MERGE = [[
mutation($input: EnablePullRequestAutoMergeInput!) {
  enablePullRequestAutoMerge(input: $input) { pullRequest { id } }
}
]]

M.DISABLE_AUTO_MERGE = [[
mutation($input: DisablePullRequestAutoMergeInput!) {
  disablePullRequestAutoMerge(input: $input) { pullRequest { id } }
}
]]

local function pull_path(state)
  return ("repos/%s/%s/pulls/%d"):format(state.owner, state.name, state.number)
end

local function issue_path(state)
  return ("repos/%s/%s/issues/%d"):format(state.owner, state.name, state.number)
end

local function rest(method, path, body)
  return { kind = "rest", method = method, path = path, body = body }
end

local function graphql(query, input)
  return { kind = "graphql", query = query, variables = { input = input } }
end

-- Splits reviewers into the user logins and team slugs the REST calls take.
local function reviewer_body(list)
  local users, teams = {}, {}
  for _, who in ipairs(list) do
    table.insert(who.kind == "team" and teams or users, who.name)
  end
  local body = { reviewers = users }
  if #teams > 0 then
    body.team_reviewers = teams
  end
  return body
end

-- The request of an action. `arg` is what the action was given: the merge method (MERGE, SQUASH or REBASE), a list
-- of reviewers ({ kind = "user"|"team", name }), a label, a person or the new text.
function M.build(state, id, arg)
  local head = state.head_sha
  if id == "merge" then
    return rest("PUT", pull_path(state) .. "/merge", { merge_method = arg:lower(), sha = head })
  elseif id == "auto_merge" then
    return graphql(
      M.ENABLE_AUTO_MERGE,
      { pullRequestId = state.id, mergeMethod = arg, expectedHeadOid = head }
    )
  elseif id == "disable_auto_merge" then
    return graphql(M.DISABLE_AUTO_MERGE, { pullRequestId = state.id })
  elseif id == "update" then
    return rest("PUT", pull_path(state) .. "/update-branch", { expected_head_sha = head })
  elseif id == "ready" then
    return graphql(M.READY, { pullRequestId = state.id })
  elseif id == "draft" then
    return graphql(M.DRAFT, { pullRequestId = state.id })
  elseif id == "close" then
    return rest("PATCH", pull_path(state), { state = "closed" })
  elseif id == "reopen" then
    return rest("PATCH", pull_path(state), { state = "open" })
  elseif id == "request_reviewers" then
    return rest("POST", pull_path(state) .. "/requested_reviewers", reviewer_body(arg))
  elseif id == "remove_reviewer" then
    return rest("DELETE", pull_path(state) .. "/requested_reviewers", reviewer_body({ arg }))
  elseif id == "labels_add" then
    return rest("POST", issue_path(state) .. "/labels", { labels = arg })
  elseif id == "labels_remove" then
    return rest("DELETE", issue_path(state) .. "/labels/" .. gh.encode_path(arg))
  elseif id == "assignees_add" then
    return rest("POST", issue_path(state) .. "/assignees", { assignees = arg })
  elseif id == "assignees_remove" then
    return rest("DELETE", issue_path(state) .. "/assignees", { assignees = { arg } })
  elseif id == "title" then
    return rest("PATCH", pull_path(state), { title = arg })
  elseif id == "description" then
    return rest("PATCH", pull_path(state), { body = arg })
  end
  error("no request for " .. tostring(id))
end

-- Sends a request built by `build` and calls `cb(err, data)`. A REST answer with no body is an empty table.
function M.send(request, cb)
  if request.kind == "graphql" then
    return gh.graphql(request.query, request.variables, cb)
  end
  local args = { "api", "-X", request.method, request.path }
  local stdin
  if request.body then
    vim.list_extend(args, { "--input", "-" })
    stdin = vim.json.encode(request.body)
  end
  gh.run(args, stdin, function(err, out)
    if err then
      return cb(err)
    end
    if not out or vim.trim(out) == "" then
      return cb(nil, {})
    end
    local ok, data = pcall(vim.json.decode, out, { luanil = { object = true, array = true } })
    cb(nil, ok and data or {})
  end)
end

-- The merge answer says `merged: false` with GitHub's reason when it declines without an HTTP error.
function M.merge_refusal(data)
  if type(data) == "table" and data.merged == false then
    return data.message or "GitHub did not merge the pull request"
  end
  return nil
end

-- Reads the live state of the pull request: `cb(err, state)`.
function M.fetch_state(target, cb)
  gh.graphql(
    M.STATE_QUERY,
    { owner = target.owner, name = target.name, number = target.number },
    function(err, data)
      if err then
        return cb(err)
      end
      local state, why = pr_state.normalize(data)
      if not state then
        return cb(why)
      end
      state.owner = state.owner or target.owner
      cb(nil, state)
    end
  )
end

-- Every item of a paginated REST list: `cb(err, items)`.
function M.fetch_list(path, cb)
  gh.json({ "api", "--paginate", "--slurp", path }, nil, function(err, pages)
    if err then
      return cb(err)
    end
    local items = {}
    for _, page in ipairs(pages or {}) do
      vim.list_extend(items, page)
    end
    cb(nil, items)
  end)
end

local function login_list(items)
  local out = {}
  for _, item in ipairs(items) do
    out[#out + 1] = item.login
  end
  return out
end

-- The people a reviewer or an assignee can be: the repository's collaborators and, for reviews, the organization's teams
-- when the repository belongs to one. Calls `cb(err, { users = { login }, teams = { slug }, teams_err })`. A failed team
-- list does not stop the people list: `teams_err` holds the message.
function M.fetch_people(state, with_teams, cb)
  local result = { users = {}, teams = {} }
  local pending = with_teams and state.owner_kind == "Organization" and 2 or 1
  local failed
  local function done()
    pending = pending - 1
    if pending == 0 then
      cb(failed, result)
    end
  end
  M.fetch_list(
    ("repos/%s/%s/collaborators?per_page=100"):format(state.owner, state.name),
    function(err, items)
      if err then
        failed = err
      else
        result.users = login_list(items)
      end
      done()
    end
  )
  if with_teams and state.owner_kind == "Organization" then
    M.fetch_list(("orgs/%s/teams?per_page=100"):format(state.owner), function(err, items)
      if err then
        result.teams_err = err
      else
        for _, team in ipairs(items) do
          result.teams[#result.teams + 1] = team.slug
        end
      end
      done()
    end)
  end
end

-- The repository's label names: `cb(err, names)`.
function M.fetch_labels(state, cb)
  M.fetch_list(
    ("repos/%s/%s/labels?per_page=100"):format(state.owner, state.name),
    function(err, items)
      if err then
        return cb(err)
      end
      local names = {}
      for _, label in ipairs(items) do
        names[#names + 1] = label.name
      end
      cb(nil, names)
    end
  )
end

-- The people who can be assigned: `cb(err, logins)`.
function M.fetch_assignable(state, cb)
  M.fetch_list(
    ("repos/%s/%s/assignees?per_page=100"):format(state.owner, state.name),
    function(err, items)
      if err then
        return cb(err)
      end
      cb(nil, login_list(items))
    end
  )
end

return M
