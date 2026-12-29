-- The priority and status marks of the Linear screens, their colors, and the order of the statuses. The marks are plain
-- Unicode, so they need no special font, and each differs in shape as well as color. A status or label takes its own
-- color from Linear, moved until it reads on the editor's background (pr_review.hl).
local config = require("linear.config")
local hl = require("pr_review.hl")

local M = {}

local LINKS = {
  LinearUrgent = "DiagnosticWarn",
  LinearPriority = "Normal",
  LinearPriorityDim = "NonText",
}

function M.setup()
  hl.setup()
  for group, link in pairs(LINKS) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

-- The mark of a priority (0 none, 1 urgent, 2 high, 3 medium, 4 low) as segments, always three columns wide: bars like
-- Linear's, the missing ones as dots.
function M.priority(priority)
  if priority == 1 then
    return { { "[!]", "LinearUrgent" } }
  elseif priority == 2 then
    return { { "▂▄▆", "LinearPriority" } }
  elseif priority == 3 then
    return { { "▂▄", "LinearPriority" }, { "·", "LinearPriorityDim" } }
  elseif priority == 4 then
    return { { "▂", "LinearPriority" }, { "··", "LinearPriorityDim" } }
  end
  return { { "---", "LinearPriorityDim" } }
end

-- The status types in workflow order, with their mark.
local TYPES = {
  { "triage", "◇" },
  { "backlog", "◌" },
  { "unstarted", "○" },
  { "started", "◐" },
  { "completed", "✓" },
  { "canceled", "✗" },
  { "duplicate", "✗" },
}
local WORKFLOW, MARK = {}, {}
for i, entry in ipairs(TYPES) do
  WORKFLOW[entry[1]] = i
  MARK[entry[1]] = entry[2]
end
-- Linear's list order: closest to done first, then away from it, then what is over.
local ACTIVE = {
  started = 1,
  unstarted = 2,
  backlog = 3,
  triage = 4,
  completed = 5,
  canceled = 6,
  duplicate = 7,
}

-- The group of a hex color as Linear writes it ("#5e6ad2").
function M.color(hex)
  return hl.label_group((hex or ""):gsub("^#", ""))
end

-- The mark of a status and its group.
function M.status(state)
  return MARK[state.type] or "○", M.color(state.color)
end

-- Whether status `a` comes before `b`. Inside a type Linear orders by position; its lists show the started ones from
-- the last position back, since the last is the closest to done.
function M.status_before(a, b)
  local workflow = config.options.status_order == "workflow"
  local rank = workflow and WORKFLOW or ACTIVE
  local ra, rb = rank[a.type] or 99, rank[b.type] or 99
  if ra ~= rb then
    return ra < rb
  end
  local pa, pb = a.position or 0, b.position or 0
  if pa ~= pb then
    if not workflow and rank[a.type] and ra < ACTIVE.completed then
      return pa > pb
    end
    return pa < pb
  end
  return a.name < b.name
end

return M
