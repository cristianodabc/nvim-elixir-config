-- The issue list page of the issue screen, laid out like the repository's Issues tab: the repository, the state
-- (Open, Closed or All, the one shown marked) with the count, the filters in use, then two rows per issue: the state
-- icon, the title and its labels in their own color, then `#12 opened 3 days ago by alice · assigned to bob · 4
-- comments`. `build` is pure: checks feed it fixture JSON with a pinned clock. pr_review.issue_screen draws it.
local conversation = require("pr_review.conversation")
local hl = require("pr_review.hl")
local icons = require("pr_review.icons")
local timefmt = require("pr_review.timefmt")

local M = {}

M.STATES = {
  { id = "open", label = "Open" },
  { id = "closed", label = "Closed" },
  { id = "all", label = "All" },
}

M.DEFAULT_FILTERS = { state = "open" }

-- The icon name and color of an issue's state: open, closed as completed, closed as not planned.
function M.state_icon(state, reason)
  if state ~= "CLOSED" then
    return "issue_open", "PRReviewStateOpen"
  elseif reason == "NOT_PLANNED" then
    return "issue_skipped", "PRReviewStateDraft"
  end
  return "issue_closed", "PRReviewStateMerged"
end

-- The filters other than the state as words: `Label bug · Assignee anyone · Author anyone · Search none`.
function M.filter_text(filters)
  local assignee = filters.assignee == "none" and "nobody" or filters.assignee or "anyone"
  local search = filters.text and vim.trim(filters.text) ~= "" and vim.trim(filters.text) or "none"
  return ("Label %s · Assignee %s · Author %s · Search %s"):format(
    filters.label or "any",
    assignee,
    filters.author or "anyone",
    search
  )
end

local function nodes(connection)
  return connection and connection.nodes or {}
end

-- The two rows of one issue as segment lists.
local function issue_rows(node, now)
  local icon, group = M.state_icon(node.state, node.stateReason)
  local title =
    { { "  " }, { icons.get(icon) .. " ", group }, { node.title or "", "PRReviewTitle" } }
  for i, label in ipairs(nodes(node.labels)) do
    title[#title + 1] = { i == 1 and "  " or " " }
    title[#title + 1] = { label.name, hl.label_group(label.color or "") }
  end
  local when = timefmt.relative(node.createdAt, now)
  local meta = {
    { "    #" .. node.number, "PRReviewSha" },
    { (" opened %s by "):format(when ~= "" and when or "?"), "PRReviewMeta" },
    { node.author and node.author.login or "ghost", "PRReviewThreadAuthor" },
  }
  local assignees = {}
  for _, user in ipairs(nodes(node.assignees)) do
    assignees[#assignees + 1] = user.login
  end
  if #assignees > 0 then
    meta[#meta + 1] = { " · assigned to ", "PRReviewMeta" }
    meta[#meta + 1] = { table.concat(assignees, ", "), "PRReviewThreadAuthor" }
  end
  local count = node.comments and node.comments.totalCount or 0
  if count > 0 then
    meta[#meta + 1] =
      { (" · %d comment%s"):format(count, count == 1 and "" or "s"), "PRReviewMeta" }
  end
  return title, meta
end

-- Lays the page out. `view` is { repo = { owner, name }, filters, data = { issues, total }|nil, state = "loading"|
-- "error"|"ready", error }; `opts.now` is the clock. Returns { lines, marks, items }: `items[row]` is
-- { kind = "state" } on the state row, { kind = "filters" } on the filter row, and { kind = "issue", key, number, url }
-- on both rows of an issue.
function M.build(view, opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local w = conversation.writer(opts.width)
  local filters = view.filters
  w.segments({
    { (" %s/%s"):format(view.repo.owner, view.repo.name), "PRReviewTitle" },
    { "  Issues", "PRReviewSection" },
  })
  local chips = { { " " } }
  for i, state in ipairs(M.STATES) do
    chips[#chips + 1] = { i == 1 and "" or "  " }
    local active = state.id == filters.state
    chips[#chips + 1] = {
      active and ("[" .. state.label .. "]") or state.label,
      active and "PRReviewTabActive" or "PRReviewMeta",
    }
  end
  if view.data then
    local total = view.data.total or #view.data.issues
    chips[#chips + 1] =
      { ("   %d issue%s"):format(total, total == 1 and "" or "s"), "PRReviewMeta" }
  end
  w.segments(chips, { kind = "state", key = "state" })
  w.add(" " .. M.filter_text(filters), "PRReviewMeta", { kind = "filters", key = "filters" })
  w.add("")
  if not view.data then
    if view.state == "error" then
      w.add(" Could not load the issues: " .. tostring(view.error), "PRReviewFail")
      w.add(" Press R to try again.", "PRReviewMeta")
    else
      w.add(" Loading the issues ...", "PRReviewMeta")
    end
    return { lines = w.lines, marks = w.marks, items = w.items }
  end
  local issues = view.data.issues
  if #issues == 0 then
    w.add("  No issues match these filters.", "PRReviewMeta")
  end
  for _, node in ipairs(issues) do
    local item =
      { kind = "issue", key = "issue:" .. node.number, number = node.number, url = node.url }
    local title, meta = issue_rows(node, now)
    w.segments(title, item)
    w.segments(meta, item)
  end
  local total = view.data.total or #issues
  if total > #issues then
    w.add("")
    w.add(
      ("  Showing the %d newest of %d issues; narrow the filters to see the rest."):format(
        #issues,
        total
      ),
      "PRReviewMeta"
    )
  end
  if view.state == "error" then
    w.add("")
    w.add(" Could not refresh: " .. tostring(view.error), "PRReviewFail")
  end
  return { lines = w.lines, marks = w.marks, items = w.items }
end

return M
