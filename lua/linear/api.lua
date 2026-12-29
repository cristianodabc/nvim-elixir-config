-- What the Linear screens read, over linear.http. Read-only: every operation here is a query. Callbacks run on the main
-- loop as `cb(err, result)`, where `err` is one plain line for the user. The key comes from LINEAR_API_KEY at each call
-- and is passed only to the HTTP call.
local filters = require("linear.filters")
local http = require("linear.http")

local M = {}

M.KEY_PAGE = "https://linear.app/settings/account/security"
M.MISSING = "LINEAR_API_KEY is not set; create a personal API key at "
  .. M.KEY_PAGE
  .. " and export it before starting nvim"
M.REJECTED = "Linear rejected LINEAR_API_KEY; check it or create a new one at " .. M.KEY_PAGE

-- Issues are read in pages of PAGE. Open issues stop at OPEN_LIMIT; closed ones at CLOSED_LIMIT unless the status
-- filter asks for them; a search at SEARCH_LIMIT. The list says so when Linear has more.
M.PAGE = 100
M.OPEN_LIMIT = 500
M.CLOSED_LIMIT = 50
M.SEARCH_LIMIT = 100
M.CHOICE_LIMIT = 1000
M.ACTIVITY_LIMIT = 500
M.CYCLE_LIMIT = 200
M.COUNT_LIMIT = 1000

local STATE = "state { id name type color position }"
local USER = "{ id name displayName }"
local CYCLE =
  "id number name startsAt endsAt isActive isFuture issueCountHistory completedIssueCountHistory"
local PAGE_INFO = "pageInfo { hasNextPage endCursor }"
local ROW = "id identifier title url priority updatedAt "
  .. STATE
  .. " assignee "
  .. USER
  .. " labels(first: 10) { nodes { name color } }"
local LINK = "id identifier title url priority " .. STATE .. " assignee " .. USER
local COMMENT = "id body url createdAt editedAt user "
  .. USER
  .. " botActor { name userDisplayName } externalUser { displayName } parent { id user "
  .. USER
  .. " }"
local HISTORY = [[
id createdAt actor ]] .. USER .. [[ botActor { name userDisplayName }
fromState { name } toState { name } fromAssignee ]] .. USER .. " toAssignee " .. USER .. [[

fromPriority toPriority fromTitle toTitle updatedDescription
addedLabels { name color } removedLabels { name color }
fromProject { name } toProject { name } fromCycle { name number } toCycle { name number }
fromEstimate toEstimate fromDueDate toDueDate
fromParent { identifier } toParent { identifier } fromTeam { name } toTeam { name }
relationChanges { identifier type } archived trashed autoArchived autoClosed]]

M.QUERIES = {
  issues = "query Issues($filter: IssueFilter, $first: Int!, $after: String) {"
    .. " issues(filter: $filter, first: $first, after: $after, orderBy: updatedAt) { nodes { "
    .. ROW
    .. " } "
    .. PAGE_INFO
    .. " } }",
  searchIssues = "query SearchIssues($term: String!, $filter: IssueFilter, $first: Int!, $after: String) {"
    .. " searchIssues(term: $term, filter: $filter, first: $first, after: $after) { nodes { "
    .. ROW
    .. " } "
    .. PAGE_INFO
    .. " } }",
  teams = "query Teams($first: Int!, $after: String) {"
    .. " teams(first: $first, after: $after) { nodes { id key name } "
    .. PAGE_INFO
    .. " } }",
  myTeams = "query MyTeams($first: Int!, $after: String) { viewer {"
    .. " teams(first: $first, after: $after) { nodes { id key name cyclesEnabled activeCycle { "
    .. CYCLE
    .. " } } "
    .. PAGE_INFO
    .. " } } }",
  cycles = "query Cycles($filter: CycleFilter, $first: Int!, $after: String) {"
    .. " cycles(filter: $filter, first: $first, after: $after) { nodes { "
    .. CYCLE
    .. " } "
    .. PAGE_INFO
    .. " } }",
  cycle = "query Cycle($id: String!) { cycle(id: $id) { " .. CYCLE .. " } }",
  cycleCounts = "query CycleCounts($filter: IssueFilter, $first: Int!, $after: String) {"
    .. " issues(filter: $filter, first: $first, after: $after) { nodes { id state { type } cycle { id } } "
    .. PAGE_INFO
    .. " } }",
  projects = "query Projects($first: Int!, $after: String) {"
    .. " projects(first: $first, after: $after, orderBy: updatedAt) { nodes { id name } "
    .. PAGE_INFO
    .. " } }",
  users = "query Users($first: Int!, $after: String) {"
    .. " users(first: $first, after: $after) { nodes "
    .. USER
    .. " "
    .. PAGE_INFO
    .. " } }",
  issueLabels = "query Labels($filter: IssueLabelFilter, $first: Int!, $after: String) {"
    .. " issueLabels(filter: $filter, first: $first, after: $after) { nodes { name } "
    .. PAGE_INFO
    .. " } }",
  workflowStates = "query Statuses($filter: WorkflowStateFilter, $first: Int!, $after: String) {"
    .. " workflowStates(filter: $filter, first: $first, after: $after) { nodes { name type position } "
    .. PAGE_INFO
    .. " } }",
  issue = "query Issue($id: String!) { issue(id: $id) { "
    .. LINK
    .. " description estimate dueDate createdAt updatedAt creator "
    .. USER
    .. " botActor { name userDisplayName } team { name issueEstimationType }"
    .. " labels(first: 50) { nodes { name color } } project { name url } cycle { name number }"
    .. " parent { "
    .. LINK
    .. " } children(first: 50) { nodes { "
    .. LINK
    .. " } pageInfo { hasNextPage } }"
    .. " relations(first: 50) { nodes { type relatedIssue { "
    .. LINK
    .. " } } } inverseRelations(first: 50) { nodes { type issue { "
    .. LINK
    .. " } } } comments(first: 100) { nodes { "
    .. COMMENT
    .. " } "
    .. PAGE_INFO
    .. " } history(first: 50) { nodes { "
    .. HISTORY
    .. " } "
    .. PAGE_INFO
    .. " } } }",
  comments = "query IssueComments($id: String!, $first: Int!, $after: String) { issue(id: $id) {"
    .. " comments(first: $first, after: $after) { nodes { "
    .. COMMENT
    .. " } "
    .. PAGE_INFO
    .. " } } }",
  history = "query IssueHistory($id: String!, $first: Int!, $after: String) { issue(id: $id) {"
    .. " history(first: $first, after: $after) { nodes { "
    .. HISTORY
    .. " } "
    .. PAGE_INFO
    .. " } } }",
}

local function one_line(text)
  return vim.trim((tostring(text):gsub("%s+", " ")))
end

-- The message for an answer that is not a success, or nil and the data. Linear answers a missing key with HTTP 401 and
-- the code AUTHENTICATION_ERROR, a rate limit with HTTP 429 and the code RATELIMITED, and other errors in `errors`,
-- which can come with HTTP 200.
function M.read(res)
  local ok, answer = pcall(vim.json.decode, res.body, { luanil = { object = true, array = true } })
  answer = ok and type(answer) == "table" and answer or nil
  local first = answer and type(answer.errors) == "table" and answer.errors[1]
  local info = first and type(first.extensions) == "table" and first.extensions or {}
  if
    res.status == 401
    or info.code == "AUTHENTICATION_ERROR"
    or info.type == "authentication error"
  then
    return M.REJECTED
  elseif res.status == 429 or info.code == "RATELIMITED" then
    return "Linear's rate limit is reached; try again "
      .. (res.retry_after and ("in %d seconds"):format(res.retry_after) or "later")
  elseif first then
    return "Linear: "
      .. one_line(info.userPresentableMessage or first.message or info.code or "unknown error")
  elseif res.status >= 400 then
    return ("Linear answered HTTP %d"):format(res.status)
  elseif not answer or type(answer.data) ~= "table" then
    return "could not read Linear's answer"
  end
  return nil, answer.data
end

-- Runs one query and calls `cb(err, data)`.
function M.graphql(query, variables, cb)
  local key = vim.trim(vim.env.LINEAR_API_KEY or "")
  if key == "" then
    return vim.schedule(function()
      cb(M.MISSING)
    end)
  end
  local body = vim.json.encode({
    query = query,
    variables = next(variables) and variables or vim.empty_dict(),
  })
  http.post(key, body, function(err, res)
    if err then
      return cb(one_line(err))
    end
    cb(M.read(res))
  end)
end

-- Follows a connection until it ends or `limit` nodes are read, then calls `cb(err, nodes, more)`; `more` says Linear
-- has further ones. An issue updated between two reads can come twice; it is kept once. `pick(data)` finds the connection in an answer; `after` starts past a page already read.
local function collect(query, variables, pick, limit, cb, after)
  local nodes, seen = {}, {}
  local function step(cursor)
    local vars = vim.tbl_extend("force", variables, {
      first = math.min(M.PAGE, limit - #nodes),
      after = cursor,
    })
    M.graphql(query, vars, function(err, data)
      if err then
        return cb(err)
      end
      local page = pick(data) or {}
      for _, node in ipairs(page.nodes or {}) do
        if not (node.id and seen[node.id]) then
          nodes[#nodes + 1] = node
          seen[node.id or node] = true
        end
      end
      local info = page.pageInfo or {}
      if info.hasNextPage and info.endCursor and #nodes < limit and #(page.nodes or {}) > 0 then
        return step(info.endCursor)
      end
      cb(nil, nodes, info.hasNextPage == true)
    end)
  end
  step(after)
end

local function root(field, variables, limit, cb)
  collect(M.QUERIES[field], variables, function(data)
    return data[field]
  end, limit, cb)
end

-- Runs `jobs` ({ [name] = function(done) }) together and calls `cb(err, results)` once: at the first error, or when all
-- are done. `done(err, nodes, more)` ends a job; its result is { nodes, more }.
local function together(jobs, cb)
  local results, left, over = {}, vim.tbl_count(jobs), false
  for name, job in pairs(jobs) do
    job(function(err, nodes, more)
      if over then
        return
      end
      if err then
        over = true
        return cb(err)
      end
      results[name] = { nodes = nodes, more = more }
      left = left - 1
      if left == 0 then
        over = true
        cb(nil, results)
      end
    end)
  end
end

-- What Linear's cycle progress leaves out of a cycle's issues.
local UNCOUNTED = { triage = true, canceled = true, duplicate = true }

-- Sets `counts = { done, all }` on each cycle that still runs or is to come, from its issues as they are now: Linear's
-- daily counts lag and can be empty for a current cycle. A past one keeps the daily counts, since its unfinished issues
-- have moved on. Past COUNT_LIMIT issues none is set. Calls `cb(err)`.
function M.count_cycles(cycles, cb)
  local running = {}
  for _, cycle in ipairs(cycles) do
    if cycle.isActive or cycle.isFuture then
      running[cycle.id] = cycle
    end
  end
  if not next(running) then
    return cb()
  end
  local ids = vim.tbl_keys(running)
  table.sort(ids)
  collect(
    M.QUERIES.cycleCounts,
    { filter = { cycle = { id = { ["in"] = ids } } } },
    function(data)
      return data.issues
    end,
    M.COUNT_LIMIT,
    function(err, nodes, more)
      if err or more then
        return cb(err)
      end
      for _, cycle in pairs(running) do
        cycle.counts = { 0, 0 }
      end
      for _, issue in ipairs(nodes) do
        local cycle = issue.cycle and running[issue.cycle.id]
        if cycle and not UNCOUNTED[issue.state.type] then
          cycle.counts[1] = cycle.counts[1] + (issue.state.type == "completed" and 1 or 0)
          cycle.counts[2] = cycle.counts[2] + 1
        end
      end
      cb()
    end
  )
end

-- The issues of a view with its filters: `cb(err, { issues, more = { open, closed, search }, cycle })`. Open and closed
-- issues are read separately, so a long history of closed ones never pushes open ones out. A cycle is read whole, its
-- closed issues too, and comes with its counts as they are now.
function M.fetch_list(view, chosen, cb)
  local filter = filters.query(view, chosen)
  if view.kind == "search" then
    return root(
      "searchIssues",
      { term = view.term, filter = next(filter) and filter or nil },
      M.SEARCH_LIMIT,
      function(err, nodes, more)
        cb(err, not err and { issues = nodes, more = { search = more } } or nil)
      end
    )
  end
  local jobs = {}
  local function stream(name, state, limit)
    jobs[name] = function(done)
      root("issues", { filter = vim.tbl_extend("force", filter, { state = state }) }, limit, done)
    end
  end
  if chosen.status then
    local closed = filters.is_closed(chosen.status.type)
    stream(closed and "closed" or "open", filter.state, M.OPEN_LIMIT)
  else
    stream("open", { type = { nin = filters.CLOSED } }, M.OPEN_LIMIT)
    stream(
      "closed",
      { type = { ["in"] = filters.CLOSED } },
      view.kind == "cycle" and M.OPEN_LIMIT or M.CLOSED_LIMIT
    )
  end
  if view.kind == "cycle" then
    jobs.cycle = function(done)
      M.graphql(M.QUERIES.cycle, { id = view.id }, function(err, data)
        local cycle = data and data.cycle
        if not cycle then
          return done(err or "Linear has no such cycle that you can read")
        end
        M.count_cycles({ cycle }, function(count_err)
          done(count_err, cycle)
        end)
      end)
    end
  end
  together(jobs, function(err, results)
    if err then
      return cb(err)
    end
    local issues, more = {}, {}
    for _, name in ipairs({ "open", "closed" }) do
      if results[name] then
        vim.list_extend(issues, results[name].nodes)
        more[name] = results[name].more
      end
    end
    cb(nil, { issues = issues, more = more, cycle = results.cycle and results.cycle.nodes })
  end)
end

-- The teams you belong to, each with `cyclesEnabled` and its current cycle in `activeCycle`.
function M.fetch_my_teams(cb)
  collect(M.QUERIES.myTeams, {}, function(data)
    return data.viewer and data.viewer.teams
  end, M.CHOICE_LIMIT, cb)
end

-- A team's cycles, newest first, up to CYCLE_LIMIT: `cb(err, cycles, more)`.
function M.fetch_cycles(team_id, cb)
  root(
    "cycles",
    { filter = { team = { id = { eq = team_id } } } },
    M.CYCLE_LIMIT,
    function(err, cycles, more)
      if err then
        return cb(err)
      end
      M.count_cycles(cycles, function(count_err)
        cb(count_err, cycles, more)
      end)
    end
  )
end

-- One issue by identifier (ABC-123) or id, with all its comments and history up to ACTIVITY_LIMIT of each. The node's
-- `more` says when Linear has older ones.
function M.fetch_issue(id, cb)
  M.graphql(M.QUERIES.issue, { id = id }, function(err, data)
    if err then
      return cb(err)
    end
    local node = data.issue
    if not node then
      return cb(("Linear has no issue %s that you can read"):format(id))
    end
    local jobs = {}
    for _, field in ipairs({ "comments", "history" }) do
      local info = node[field] and node[field].pageInfo or {}
      if info.hasNextPage and info.endCursor then
        jobs[field] = function(done)
          collect(M.QUERIES[field], { id = node.id }, function(page)
            return page.issue and page.issue[field]
          end, M.ACTIVITY_LIMIT, done, info.endCursor)
        end
      end
    end
    if not next(jobs) then
      return cb(nil, node)
    end
    together(jobs, function(more_err, results)
      if more_err then
        return cb(more_err)
      end
      for field, result in pairs(results) do
        vim.list_extend(node[field].nodes, result.nodes)
        node.more = node.more or result.more
      end
      cb(nil, node)
    end)
  end)
end

function M.fetch_teams(cb)
  root("teams", {}, M.CHOICE_LIMIT, cb)
end

function M.fetch_projects(cb)
  root("projects", {}, M.CHOICE_LIMIT, cb)
end

function M.fetch_users(cb)
  root("users", {}, M.CHOICE_LIMIT, cb)
end

-- The names of the labels that can be on an issue, each once: teams often have a label of the same name.
function M.fetch_labels(cb)
  root(
    "issueLabels",
    { filter = { isGroup = { eq = false } } },
    M.CHOICE_LIMIT,
    function(err, nodes)
      if err then
        return cb(err)
      end
      local names, seen = {}, {}
      for _, label in ipairs(nodes) do
        if not seen[label.name] then
          seen[label.name] = true
          names[#names + 1] = label.name
        end
      end
      table.sort(names, function(a, b)
        return a:lower() < b:lower()
      end)
      cb(nil, names)
    end
  )
end

-- The statuses to filter by, a team's own in a team's view.
function M.fetch_statuses(view, cb)
  local team = view.kind == "team" and view.id or view.kind == "cycle" and view.team.id
  local vars = team and { filter = { team = { id = { eq = team } } } } or {}
  root("workflowStates", vars, M.CHOICE_LIMIT, cb)
end

return M
