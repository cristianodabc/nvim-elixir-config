-- The Checks view: every check run and commit status of the head commit, grouped by workflow the way GitHub groups
-- them (a check with no workflow goes under its app, a commit status under Statuses), each with its state as an icon
-- and a color and how long it ran when that is known. `<cr>` and the browser key open the selected check's details
-- page. `normalize` and `build` are pure.
local icons = require("pr_review.icons")
local timefmt = require("pr_review.timefmt")

local M = {}

-- The state of a check run or status, as the view names it: success, failure, pending or skipped, with the word shown.
local CONCLUSION = {
  SUCCESS = { "success", "success" },
  NEUTRAL = { "skipped", "neutral" },
  SKIPPED = { "skipped", "skipped" },
  FAILURE = { "failure", "failure" },
  ERROR = { "failure", "error" },
  CANCELLED = { "failure", "canceled" },
  TIMED_OUT = { "failure", "timed out" },
  ACTION_REQUIRED = { "failure", "action required" },
  STARTUP_FAILURE = { "failure", "startup failure" },
}

local STATUS = {
  SUCCESS = { "success", "success" },
  FAILURE = { "failure", "failure" },
  ERROR = { "failure", "error" },
  PENDING = { "pending", "pending" },
  EXPECTED = { "pending", "expected" },
}

-- The icon name (pr_review.icons) and group of each state.
M.SYMBOLS = {
  success = { "ok", "PRReviewOk" },
  failure = { "fail", "PRReviewFail" },
  pending = { "wait", "PRReviewWait" },
  skipped = { "skipped", "PRReviewSkip" },
}

local ORDER = { failure = 1, pending = 2, success = 3, skipped = 4 }

-- One node of the status rollup as a row: { name, state, label, url, seconds, app }.
local function row_of(node)
  if node.__typename == "StatusContext" then
    local pair = STATUS[node.state] or { "pending", (node.state or "pending"):lower() }
    return {
      name = node.context or "status",
      state = pair[1],
      label = pair[2],
      url = node.targetUrl,
      app = node.description or "commit status",
      group = "Statuses",
      detail = node.description or "",
    }
  end
  local pair
  if node.status ~= "COMPLETED" then
    pair = { "pending", ((node.status or "pending"):lower():gsub("_", " ")) }
  else
    pair = CONCLUSION[node.conclusion or ""]
      or { "failure", (node.conclusion or "unknown"):lower() }
  end
  local suite = node.checkSuite or {}
  local workflow = suite.workflowRun
    and suite.workflowRun.workflow
    and suite.workflowRun.workflow.name
  local app = suite.app and suite.app.name
  local seconds = node.status == "COMPLETED" and timefmt.between(node.startedAt, node.completedAt)
    or nil
  return {
    name = node.name or "check",
    state = pair[1],
    label = pair[2],
    url = node.detailsUrl or node.url,
    seconds = seconds,
    app = (workflow and app) and (workflow .. " · " .. app) or workflow or app or "",
    group = workflow or app or "Other checks",
    detail = "",
  }
end

-- The lazy GraphQL node as the view keeps it: { rows, truncated }, failing checks first, then pending, then the rest.
function M.normalize(node)
  local commit = node.commits and node.commits.nodes and node.commits.nodes[1]
  local rollup = commit and commit.commit and commit.commit.statusCheckRollup
  local contexts = rollup and rollup.contexts
  local rows = {}
  for i, raw in ipairs(contexts and contexts.nodes or {}) do
    local row = row_of(raw)
    row.seq = i
    rows[#rows + 1] = row
  end
  table.sort(rows, function(a, b)
    if a.state ~= b.state then
      return ORDER[a.state] < ORDER[b.state]
    end
    return a.seq < b.seq
  end)
  return {
    rows = rows,
    truncated = contexts and contexts.pageInfo and contexts.pageInfo.hasNextPage or false,
  }
end

-- "2 passed · 1 failed · 1 pending" for the rows, or "no checks".
function M.summary(rows)
  local counts = { success = 0, failure = 0, pending = 0, skipped = 0 }
  for _, row in ipairs(rows) do
    counts[row.state] = counts[row.state] + 1
  end
  local parts = {}
  for _, entry in ipairs({
    { "failure", "failed" },
    { "pending", "pending" },
    { "success", "passed" },
    { "skipped", "skipped" },
  }) do
    if counts[entry[1]] > 0 then
      parts[#parts + 1] = ("%d %s"):format(counts[entry[1]], entry[2])
    end
  end
  return #parts > 0 and table.concat(parts, " · ") or "no checks"
end

local function pad(text, width)
  return text .. string.rep(" ", width - vim.fn.strdisplaywidth(text))
end

-- The rows in groups: { { name, worst, rows } }, the group with the worst state first, then by name.
function M.groups(rows)
  local by_name, out = {}, {}
  for _, row in ipairs(rows) do
    local group = by_name[row.group or "Other checks"]
    if not group then
      group = { name = row.group or "Other checks", worst = row.state, rows = {} }
      by_name[group.name] = group
      out[#out + 1] = group
    end
    if ORDER[row.state] < ORDER[group.worst] then
      group.worst = row.state
    end
    group.rows[#group.rows + 1] = row
  end
  table.sort(out, function(a, b)
    if a.worst ~= b.worst then
      return ORDER[a.worst] < ORDER[b.worst]
    end
    return a.name:lower() < b.name:lower()
  end)
  return out
end

-- Lays the list out. `opts`: `state` "loading" or "error" with `error`. Returns { lines, marks, items } with
-- `items[row] = { kind = "check", key = "check:" .. row.seq, check = row }` on a check row; a group's heading has none.
function M.build(data, opts)
  opts = opts or {}
  local lines, marks, items = {}, {}, {}
  local function add(text, group, item)
    lines[#lines + 1] = text
    items[#lines] = item
    if group then
      marks[#marks + 1] = { #lines, 0, #text, group }
    end
    return #lines
  end
  if not data then
    if opts.state == "error" then
      add(" Could not load the checks: " .. tostring(opts.error), "PRReviewFail")
      add(" Press R to try again.", "PRReviewMeta")
    else
      add(" Loading the checks ...", "PRReviewMeta")
    end
    return { lines = lines, marks = marks, items = items }
  end
  add((" Checks  %d  %s"):format(#data.rows, M.summary(data.rows)), "PRReviewSection")
  add("")
  if #data.rows == 0 then
    add("  No checks ran on this commit.", "PRReviewMeta")
  end
  local name_width, label_width, time_width = 0, 0, 0
  for _, row in ipairs(data.rows) do
    row.time = row.seconds and timefmt.duration(row.seconds) or ""
    name_width = math.max(name_width, math.min(vim.fn.strdisplaywidth(row.name), 48))
    label_width = math.max(label_width, #row.label)
    time_width = math.max(time_width, #row.time)
  end
  for g, group in ipairs(M.groups(data.rows)) do
    if g > 1 then
      add("")
    end
    local symbol = M.SYMBOLS[group.worst]
    local icon = icons.get(symbol[1])
    local count = ("  %d check%s"):format(#group.rows, #group.rows == 1 and "" or "s")
    local head = " " .. icon .. " " .. group.name
    local n = add(head .. count)
    marks[#marks + 1] = { n, 1, 1 + #icon, symbol[2] }
    marks[#marks + 1] = { n, 1 + #icon + 1, #head, "PRReviewFolder" }
    marks[#marks + 1] = { n, #head, #head + #count, "PRReviewMeta" }
    for _, row in ipairs(group.rows) do
      local mark = M.SYMBOLS[row.state]
      local glyph = icons.get(mark[1])
      local lead = "   " .. glyph .. " "
      local text = ("%s%s  %s  %s"):format(
        lead,
        pad(row.name, name_width),
        pad(row.label, label_width),
        pad(row.time, time_width)
      )
      if row.detail ~= "" then
        text = text .. "  " .. row.detail
      else
        text = text:gsub("%s+$", "")
      end
      local r = add(text, nil, { kind = "check", key = "check:" .. row.seq, check = row })
      marks[#marks + 1] = { r, 3, 3 + #glyph, mark[2] }
      local label_from = #lead + #pad(row.name, name_width) + 2
      marks[#marks + 1] = { r, label_from, label_from + #row.label, mark[2] }
      if row.detail ~= "" then
        marks[#marks + 1] = { r, #text - #row.detail, #text, "PRReviewMeta" }
      end
    end
  end
  if data.truncated then
    add("")
    add("  Only the first 100 checks are shown.", "PRReviewMeta")
  end
  return { lines = lines, marks = marks, items = items }
end

return M
