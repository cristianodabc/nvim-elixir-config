-- The pull request's header as the page shows it: the title with its number, the state, `author wants to merge N
-- commits into base from head` with how long ago, and the sidebar facts (Reviewers with each one's state, Assignees,
-- Labels in their own color, Milestone, linked issues) as aligned rows. Everything is foreground color, weight and
-- spacing: no background is set. Pure apart from the label color groups (pr_review.hl); the panel and the Conversation
-- view draw what these return.
local hl = require("pr_review.hl")
local icons = require("pr_review.icons")
local timefmt = require("pr_review.timefmt")

local M = {}

M.STATES = {
  OPEN = { label = "Open", icon = "open", hl = "PRReviewStateOpen" },
  DRAFT = { label = "Draft", icon = "draft", hl = "PRReviewStateDraft" },
  MERGED = { label = "Merged", icon = "merged", hl = "PRReviewStateMerged" },
  CLOSED = { label = "Closed", icon = "closed", hl = "PRReviewStateClosed" },
}

-- `icon Open` and its group, for a pull request state (OPEN, DRAFT, MERGED or CLOSED).
function M.pill(state)
  local info = M.STATES[state] or M.STATES.OPEN
  return { text = icons.get(info.icon) .. " " .. info.label, hl = info.hl }
end

M.REVIEW = {
  APPROVED = { "approved", "PRReviewOk" },
  CHANGES_REQUESTED = { "changes", "PRReviewFail" },
  COMMENTED = { "commented", "PRReviewMeta" },
  DISMISSED = { "skipped", "PRReviewSkip" },
  PENDING = { "pending", "PRReviewWait" },
}

local join = require("pr_review.segments").join

local function width_of(segments)
  local text = join(segments)
  return vim.fn.strdisplaywidth(text)
end

local LABEL_WIDTH = 9
local INDENT = 1 + LABEL_WIDTH + 2

-- Lays `items` (each a list of segments) out after `label`, wrapping at `width` columns with the rest under the first
-- item. Returns a list of segment lists, one per row.
local function flow(label, items, width)
  local rows, row, used = {}, nil, 0
  local function start(first)
    row = {
      {
        first and (" " .. label .. string.rep(" ", LABEL_WIDTH - #label + 2))
          or string.rep(" ", INDENT),
        first and "PRReviewMeta" or nil,
      },
    }
    used = INDENT
    rows[#rows + 1] = row
  end
  start(true)
  for i, item in ipairs(items) do
    local w = width_of(item)
    if i > 1 and width and used + 2 + w > width then
      start(false)
    elseif i > 1 then
      row[#row + 1] = { "  " }
      used = used + 2
    end
    for _, seg in ipairs(item) do
      row[#row + 1] = seg
    end
    used = used + w
  end
  return rows
end

local function excerpt(text, max)
  if vim.fn.strdisplaywidth(text) > max then
    return vim.fn.strcharpart(text, 0, max - 1) .. "…"
  end
  return text
end

-- The sidebar facts as { lines, marks, issues } with `marks` as { row, from, to, group }: only the rows that have
-- something. `issues[row]` is the number of the linked issue a Linked row starts with. `width` wraps a long list under
-- its label.
function M.facts(pr, width)
  local rows = {}
  local function add(label, items)
    if #items > 0 then
      vim.list_extend(rows, flow(label, items, width))
    end
  end
  local reviewers = {}
  for _, who in ipairs(pr.review_states or {}) do
    local style = M.REVIEW[who.state] or M.REVIEW.COMMENTED
    reviewers[#reviewers + 1] = { { icons.get(style[1]), style[2] }, { " " .. who.name } }
  end
  add("Reviewers", reviewers)
  local assignees = {}
  for _, name in ipairs(pr.assignees or {}) do
    assignees[#assignees + 1] = { { name, "PRReviewThreadAuthor" } }
  end
  add("Assignees", assignees)
  local labels = {}
  for _, label in ipairs(pr.labels or {}) do
    labels[#labels + 1] = { { label.name, hl.label_group(label.color or "") } }
  end
  add("Labels", labels)
  if pr.milestone then
    add("Milestone", { { { pr.milestone } } })
  end
  local linked = {}
  for _, issue in ipairs(pr.linked or {}) do
    local number = "#" .. issue.number
    linked[#linked + 1] = {
      { number, "PRReviewSha" },
      { " " .. excerpt(issue.title, math.max((width or 60) - INDENT - #number - 2, 8)) },
    }
  end
  local first_linked = #rows + 1
  add("Linked", linked)
  local lines, marks, issues = {}, {}, {}
  for r, segments in ipairs(rows) do
    local text, row_marks = join(segments)
    lines[r] = text
    for _, mark in ipairs(row_marks) do
      marks[#marks + 1] = { r, mark[1], mark[2], mark[3] }
    end
    local number = r >= first_linked
      and (text:match("^%s*Linked%s+#(%d+)") or text:match("^%s*#(%d+)"))
    if number then
      issues[r] = tonumber(number)
    end
  end
  return { lines = lines, marks = marks, issues = issues }
end

-- `author wants to merge 3 commits into main from feature/start`, as segments; a merged pull request says who merged.
local function sentence(pr)
  local count = pr.commit_count
  local commits = count and (" %d commit%s"):format(count, count == 1 and "" or "s") or ""
  local who = pr.state == "MERGED" and pr.merged_by or pr.author
  local verb = pr.state == "MERGED" and " merged" or " wants to merge"
  local segments = { { who, "PRReviewThreadAuthor" }, { verb .. commits, "PRReviewMeta" } }
  if pr.base_ref and pr.head_ref then
    vim.list_extend(segments, {
      { " into ", "PRReviewMeta" },
      { pr.base_ref, "PRReviewBranch" },
      { " from ", "PRReviewMeta" },
      { pr.head_ref, "PRReviewBranch" },
    })
  end
  return segments
end

-- The header of the Conversation view as { lines, marks, issues }: the title with `#number`, the state and the
-- sentence with its time, then the facts; `issues[row]` is the linked issue a row names. `opts.now` is the clock,
-- `opts.width` where long lists wrap.
function M.build(pr, opts)
  opts = opts or {}
  local lines, marks = {}, {}
  local function add(segments)
    local text, row_marks = join(segments)
    lines[#lines + 1] = text
    for _, mark in ipairs(row_marks) do
      marks[#marks + 1] = { #lines, mark[1], mark[2], mark[3] }
    end
  end
  add({ { " " .. pr.title, "PRReviewTitle" }, { "  #" .. pr.number, "PRReviewMeta" } })
  local pill = M.pill(pr.state)
  local segments = { { " " }, { pill.text, pill.hl }, { "  " } }
  vim.list_extend(segments, sentence(pr))
  local at = pr.state == "MERGED" and pr.merged_at or pr.created_at
  local when = at and timefmt.relative(at, opts.now) or ""
  if when ~= "" then
    segments[#segments + 1] = { " · " .. when, "PRReviewMeta" }
  end
  add(segments)
  local facts = M.facts(pr, opts.width)
  local issues = {}
  if #facts.lines > 0 then
    add({ { "" } })
    local base = #lines
    for _, line in ipairs(facts.lines) do
      lines[#lines + 1] = line
    end
    for _, mark in ipairs(facts.marks) do
      marks[#marks + 1] = { mark[1] + base, mark[2], mark[3], mark[4] }
    end
    for r, number in pairs(facts.issues) do
      issues[r + base] = number
    end
  end
  return { lines = lines, marks = marks, issues = issues }
end

return M
