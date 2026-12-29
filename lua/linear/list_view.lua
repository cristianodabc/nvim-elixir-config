-- The issue list, laid out like Linear's: the view and its filters on top, then the issues under a heading per status
-- with its count. A row is one line: the priority mark, the identifier, the status mark and the title on the left, the
-- labels, the assignee and the last update on the right. `build` is pure: checks feed it sample data with a pinned
-- clock. linear.screen draws it.
local conversation = require("pr_review.conversation")
local cycle_view = require("linear.cycle_view")
local filters = require("linear.filters")
local list = require("pr_review.list")
local marks = require("linear.marks")

local M = {}

M.LABELS = 3
local MIN_TITLE = 24
local AGE_WIDTH = 8

local function width_of(segments)
  local n = 0
  for _, seg in ipairs(segments) do
    n = n + vim.fn.strdisplaywidth(seg[1])
  end
  return n
end

-- `text` in at most `max` columns, with an ellipsis when cut.
function M.cut(text, max)
  if vim.fn.strdisplaywidth(text) <= max then
    return text
  end
  local out = vim.fn.strcharpart(text, 0, max - 1)
  while vim.fn.strdisplaywidth(out) > max - 1 do
    out = vim.fn.strcharpart(out, 0, vim.fn.strchars(out) - 1)
  end
  return out .. "…"
end

local function person(user)
  return user and (user.displayName or user.name) or nil
end

M.person = person

-- The issues grouped by status: { { state, issues } } in Linear's order. Statuses of the same name and type in several
-- teams share a group. Inside a group the most urgent come first, then the last updated.
function M.groups(issues)
  local groups, by_key = {}, {}
  for _, issue in ipairs(issues) do
    local key = issue.state.type .. "\0" .. issue.state.name:lower()
    if not by_key[key] then
      by_key[key] = { state = issue.state, issues = {} }
      groups[#groups + 1] = by_key[key]
    end
    table.insert(by_key[key].issues, issue)
  end
  table.sort(groups, function(a, b)
    return marks.status_before(a.state, b.state)
  end)
  local function urgency(issue)
    return issue.priority == 0 and 5 or issue.priority
  end
  for _, group in ipairs(groups) do
    table.sort(group.issues, function(a, b)
      if urgency(a) ~= urgency(b) then
        return urgency(a) < urgency(b)
      end
      if a.updatedAt ~= b.updatedAt then
        return a.updatedAt > b.updatedAt
      end
      return a.identifier < b.identifier
    end)
  end
  return groups
end

local function issue_row(issue, now, width, id_width)
  local mark, group = marks.status(issue.state)
  local left = { { "  " } }
  vim.list_extend(left, marks.priority(issue.priority))
  vim.list_extend(left, {
    { " " .. issue.identifier .. (" "):rep(id_width - #issue.identifier), "PRReviewMeta" },
    { " " .. mark .. " ", group },
  })
  local ago = list.ago(issue.updatedAt, now)
  local tail = {
    {
      "  " .. (person(issue.assignee) or "-"),
      issue.assignee and "PRReviewThreadAuthor" or "PRReviewMeta",
    },
    { "  " .. (" "):rep(AGE_WIDTH - #ago) .. ago, "PRReviewMeta" },
  }
  local labels = {}
  for i, label in ipairs(issue.labels and issue.labels.nodes or {}) do
    if i <= M.LABELS then
      labels[#labels + 1] = { "  " .. label.name, marks.color(label.color) }
    end
  end
  local room = width - width_of(left) - width_of(tail)
  -- A narrow window drops labels before it cuts the title short.
  while #labels > 0 and room - width_of(labels) < MIN_TITLE do
    table.remove(labels)
  end
  local title = M.cut(issue.title, math.max(room - width_of(labels), MIN_TITLE))
  local gap = math.max(room - width_of(labels) - vim.fn.strdisplaywidth(title), 0)
  left[#left + 1] = { title }
  left[#left + 1] = { (" "):rep(gap) }
  vim.list_extend(left, labels)
  vim.list_extend(left, tail)
  return left
end

local function plural(n)
  return ("%d issue%s"):format(n, n == 1 and "" or "s")
end

-- What Linear has beyond the rows shown, or nil.
local function more_text(data)
  local more = data.more or {}
  local parts = {}
  if more.open then
    parts[#parts + 1] = "open"
  end
  if more.closed then
    parts[#parts + 1] = "closed"
  end
  if more.search then
    return "Linear has more matches; use other words or a filter to narrow them."
  elseif #parts > 0 then
    return ("Linear has more %s issues; these are the last updated. A filter narrows them."):format(
      table.concat(parts, " and ")
    )
  end
end

-- Lays the page out. `view` is { view, filters, data = { issues, more }|nil, state = "loading"|"ready"|"error", error };
-- `opts` is { now, width }. Returns { lines, marks, items, first }: `items[row]` is { kind = "view" } on the view row,
-- { kind = "filters" } on the filter row and { kind = "issue", key, identifier, url, title } on an issue; `first` is the
-- first issue's row.
function M.build(page, opts)
  opts = opts or {}
  local now, width = opts.now or os.time(), opts.width or 100
  local w = conversation.writer(width)
  w.segments({
    { " Linear", "PRReviewSection" },
    { "  " .. filters.title(page.view), "PRReviewTitle" },
  })
  if page.view.kind == "cycle" then
    w.add(" " .. cycle_view.summary(page.view.cycle, now), "PRReviewMeta")
  end
  local chips = { { " " } }
  for i, view in ipairs(filters.VIEWS) do
    local active = view.kind == page.view.kind
    chips[#chips + 1] = { i == 1 and "" or "  " }
    chips[#chips + 1] = {
      active and ("[" .. view.label .. "]") or view.label,
      active and "PRReviewTabActive" or "PRReviewMeta",
    }
  end
  if page.data then
    chips[#chips + 1] = { "   " .. plural(#page.data.issues), "PRReviewMeta" }
  end
  w.segments(chips, { kind = "view", key = "view" })
  w.add(
    " " .. filters.text(page.view, page.filters),
    "PRReviewMeta",
    { kind = "filters", key = "filters" }
  )
  w.add("")
  if not page.data then
    if page.state == "error" then
      w.add(" " .. tostring(page.error), "PRReviewFail")
      w.add(" Press r to try again.", "PRReviewMeta")
    else
      w.add(" Loading the issues ...", "PRReviewMeta")
    end
    return { lines = w.lines, marks = w.marks, items = w.items }
  end
  if page.state == "error" then
    w.add(" Could not refresh: " .. tostring(page.error), "PRReviewFail")
    w.add("")
  end
  local issues, first = page.data.issues, nil
  if #issues == 0 then
    w.add("  No issues here.", "PRReviewMeta")
    if next(page.filters) then
      w.add("  Press X to clear the filters.", "PRReviewMeta")
    end
  end
  local id_width = 0
  for _, issue in ipairs(issues) do
    id_width = math.max(id_width, #issue.identifier)
  end
  for i, group in ipairs(M.groups(issues)) do
    if i > 1 then
      w.add("")
    end
    local mark, color = marks.status(group.state)
    w.segments({
      { " " .. mark .. " ", color },
      { group.state.name, "PRReviewTitle" },
      { "  " .. #group.issues, "PRReviewMeta" },
    }, { kind = "status", key = "status:" .. group.state.type .. ":" .. group.state.name })
    for _, issue in ipairs(group.issues) do
      local row = w.segments(issue_row(issue, now, width, id_width), {
        kind = "issue",
        key = "issue:" .. issue.id,
        identifier = issue.identifier,
        url = issue.url,
        title = issue.title,
      })
      first = first or row
    end
  end
  local more = more_text(page.data)
  if more then
    w.add("")
    w.add("  " .. more, "PRReviewMeta")
  end
  return { lines = w.lines, marks = w.marks, items = w.items, first = first }
end

return M
