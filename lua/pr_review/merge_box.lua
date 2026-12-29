-- The merge box at the bottom of Conversation, as GitHub shows it: whether the reviews allow the merge, how the checks
-- stand, whether the branch conflicts or is out of date, and the actions that apply, each with the key that already
-- runs it. A thin rule above it, icons and foreground colors only. `build` is pure.
local icons = require("pr_review.icons")

local M = {}

local OK, FAIL, WAIT, QUIET = "PRReviewOk", "PRReviewFail", "PRReviewWait", "PRReviewMeta"

local function plural(n, word)
  return ("%d %s%s"):format(n, word, n == 1 and "" or "s")
end

local function names_with(pr, state)
  local out = {}
  for _, who in ipairs(pr.review_states or {}) do
    if who.state == state then
      out[#out + 1] = who.name
    end
  end
  return out
end

-- The review row: { icon, group, text, detail } or nil when nothing is known.
local function review_row(pr)
  local changes = names_with(pr, "CHANGES_REQUESTED")
  local approvals = names_with(pr, "APPROVED")
  if pr.review_decision == "CHANGES_REQUESTED" or #changes > 0 then
    return {
      "changes",
      FAIL,
      "Changes requested",
      #changes > 0 and (table.concat(changes, ", ") .. " requested changes") or "",
    }
  elseif pr.review_decision == "APPROVED" then
    return {
      "approved",
      OK,
      "Changes approved",
      #approvals > 0 and (table.concat(approvals, ", ") .. " approved") or "",
    }
  elseif pr.review_decision == "REVIEW_REQUIRED" then
    return { "pending", WAIT, "Review required", "an approving review is required" }
  elseif #approvals > 0 then
    return {
      "approved",
      OK,
      plural(#approvals, "approving review"),
      table.concat(approvals, ", "),
    }
  end
end

-- The checks row, or nil when the pull request has none.
local function checks_row(pr)
  local c = pr.checks
  if not c or c.total == 0 then
    return nil
  end
  local rest = {}
  if c.pending > 0 and c.failed > 0 then
    rest[#rest + 1] = c.pending .. " pending"
  end
  if c.passed > 0 and (c.failed > 0 or c.pending > 0) then
    rest[#rest + 1] = c.passed .. " passed"
  end
  if c.failed > 0 then
    return { "fail", FAIL, plural(c.failed, "failing check"), table.concat(rest, " · ") }
  elseif c.pending > 0 then
    return {
      "wait",
      WAIT,
      "Checks have not finished",
      table.concat({ c.pending .. " pending", unpack(rest) }, " · "),
    }
  end
  return { "ok", OK, "All checks have passed", plural(c.passed, "successful check") }
end

-- The branch rows: conflicts, out of date, blocked.
local function branch_rows(pr)
  local base = pr.base_ref or "the base branch"
  local rows = {}
  if pr.mergeable == "CONFLICTING" then
    rows[#rows + 1] = { "fail", FAIL, "This branch has conflicts", "resolve them locally" }
  elseif pr.mergeable == "MERGEABLE" then
    rows[#rows + 1] = { "ok", OK, "This branch has no conflicts", "with " .. base }
  elseif pr.mergeable == "UNKNOWN" then
    rows[#rows + 1] = { "wait", WAIT, "Checking for conflicts", "" }
  end
  if pr.merge_state == "BEHIND" then
    rows[#rows + 1] = { "wait", WAIT, "This branch is out of date", base .. " has new commits" }
  elseif pr.merge_state == "BLOCKED" and pr.state == "OPEN" then
    rows[#rows + 1] = { "fail", FAIL, "Merging is blocked", "the branch rules are not met" }
  end
  return rows
end

-- The actions that apply: { action, label, key }. Each runs through pr_review.pr_actions, which asks first.
local function actions(pr)
  if pr.state == "CLOSED" then
    return { { "reopen", "Reopen the pull request", "A" } }
  elseif pr.state == "DRAFT" then
    return { { "ready", "Mark ready for review and request reviewers", "gd" } }
  elseif pr.state ~= "OPEN" then
    return {}
  end
  local out = { { "merge", "Merge into " .. (pr.base_ref or "the base branch"), "M" } }
  if pr.merge_state == "BEHIND" then
    out[#out + 1] = { "update", "Update branch", "gu" }
  end
  return out
end

-- The box as { lines, marks, items }: `items[row]` is { kind = "merge_action", action, key } on an action row. Rows are
-- 1-based and start at the rule. `opts.width` is the length of the rule.
function M.build(pr, opts)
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
  add(" " .. string.rep("─", math.max(math.min((opts.width or 60) - 2, 76), 10)), QUIET)
  local rows = {}
  if pr.state == "MERGED" then
    rows[1] = { "merged", "PRReviewStateMerged", "Pull request successfully merged and closed", "" }
  elseif pr.state == "CLOSED" then
    rows[1] = { "closed", "PRReviewStateClosed", "This pull request is closed", "" }
  else
    if pr.state == "DRAFT" then
      rows[#rows + 1] = {
        "draft",
        "PRReviewStateDraft",
        "This pull request is a draft",
        "a draft cannot be merged",
      }
    end
    rows[#rows + 1] = review_row(pr)
    rows[#rows + 1] = checks_row(pr)
    vim.list_extend(rows, branch_rows(pr))
  end
  local width = 0
  for _, row in ipairs(rows) do
    width = math.max(width, vim.fn.strdisplaywidth(row[3]))
  end
  for _, row in ipairs(rows) do
    local icon = icons.get(row[1])
    local head = " " .. icon .. " " .. row[3]
    local text = head
      .. (
        row[4] ~= ""
          and (string.rep(" ", width - vim.fn.strdisplaywidth(row[3])) .. "  " .. row[4])
        or ""
      )
    local n = add(text)
    marks[#marks + 1] = { n, 1, 1 + #icon, row[2] }
    if row[4] ~= "" then
      marks[#marks + 1] = { n, #text - #row[4], #text, QUIET }
    end
  end
  local todo = actions(pr)
  if #todo > 0 then
    add("")
    local label_width = 0
    for _, action in ipairs(todo) do
      label_width = math.max(label_width, vim.fn.strdisplaywidth(action[2]))
    end
    for _, action in ipairs(todo) do
      local text = ("   %s%s  %s"):format(
        action[2],
        string.rep(" ", label_width - vim.fn.strdisplaywidth(action[2])),
        action[3]
      )
      local n =
        add(text, nil, { kind = "merge_action", key = "merge:" .. action[1], action = action[1] })
      marks[#marks + 1] = { n, #text - #action[3], #text, "PRReviewHintKey" }
    end
  end
  return { lines = lines, marks = marks, items = items }
end

return M
