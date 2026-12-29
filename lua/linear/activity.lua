-- An issue's history as sentences. Linear's history entry (IssueHistory) holds every change made at once; each becomes
-- its own row: { actor, at, segments }. Pure apart from the label color groups.
local filters = require("linear.filters")
local marks = require("linear.marks")

local M = {}

local META = "PRReviewMeta"

function M.person(user)
  return user and (user.displayName or user.name) or nil
end

-- Who did it: a user, or the integration and whoever it acted for. Linear itself when neither is named.
function M.actor(user, bot)
  local name = M.person(user)
  if name then
    return name
  elseif bot and bot.name then
    return bot.userDisplayName and ("%s (%s)"):format(bot.userDisplayName, bot.name) or bot.name
  end
  return "Linear"
end

function M.cycle(cycle)
  return cycle and (cycle.name or ("Cycle %g"):format(cycle.number)) or nil
end

local SHIRTS = { [1] = "XS", [2] = "S", [3] = "M", [5] = "L", [8] = "XL" }

-- An estimate in the team's scale: Linear stores T-shirt sizes as numbers.
function M.estimate(value, scale)
  if not value then
    return nil
  end
  if scale == "tShirt" and SHIRTS[value] then
    return SHIRTS[value]
  end
  return ("%g point%s"):format(value, value == 1 and "" or "s")
end

-- What each relation change says, from the codes the schema documents; the identifier follows.
local RELATION = {
  ax = "marked this as blocking",
  rx = "removed this as blocking",
  ab = "marked this as blocked by",
  rb = "removed this as blocked by",
  ar = "added the related issue",
  rr = "removed the related issue",
  ad = "marked this as a duplicate of",
  rd = "unmarked this as a duplicate of",
  am = "marked as a duplicate of this",
  rm = "unmarked as a duplicate of this",
  br = "resolved the blocker",
  bo = "reopened the blocker",
  xr = "resolved this, which was blocking",
  xo = "reopened this, which is blocking",
}

-- The changes of one history entry, each a list of segments that follows the actor's name. An entry with nothing this
-- page knows gives none.
function M.changes(h, scale)
  local out = {}
  local function say(...)
    out[#out + 1] = { ... }
  end
  -- "set X to B", "changed X from A to B" or "removed X A".
  local function moved(what, from, to)
    if from and to then
      say({ " changed " .. what .. " from ", META }, { from }, { " to ", META }, { to })
    elseif to then
      say({ " set " .. what .. " to ", META }, { to })
    elseif from then
      say({ " removed " .. what .. " ", META }, { from })
    end
  end
  local function name(entity)
    return entity and entity.name
  end
  if h.toState then
    if h.fromState then
      say({ " moved from ", META }, { h.fromState.name }, { " to ", META }, { h.toState.name })
    else
      say({ " set the status to ", META }, { h.toState.name })
    end
  end
  if h.toAssignee then
    say({ " assigned ", META }, { M.person(h.toAssignee), "PRReviewThreadAuthor" })
  elseif h.fromAssignee then
    say({ " unassigned ", META }, { M.person(h.fromAssignee), "PRReviewThreadAuthor" })
  end
  if h.toPriority and h.toPriority ~= h.fromPriority then
    local label = filters.PRIORITY[h.toPriority] or tostring(h.toPriority)
    say({ " set the priority to ", META }, { label })
  end
  for _, change in ipairs({
    { " added the label ", h.addedLabels },
    { " removed the label ", h.removedLabels },
  }) do
    for _, label in ipairs(change[2] or {}) do
      say({ change[1], META }, { label.name, marks.color(label.color) })
    end
  end
  moved("the title", h.fromTitle, h.toTitle)
  if h.updatedDescription then
    say({ " updated the description", META })
  end
  moved("the project", name(h.fromProject), name(h.toProject))
  moved("the cycle", M.cycle(h.fromCycle), M.cycle(h.toCycle))
  moved("the estimate", M.estimate(h.fromEstimate, scale), M.estimate(h.toEstimate, scale))
  moved("the due date", h.fromDueDate, h.toDueDate)
  moved(
    "the parent",
    h.fromParent and h.fromParent.identifier,
    h.toParent and h.toParent.identifier
  )
  moved("the team", name(h.fromTeam), name(h.toTeam))
  for _, change in ipairs(h.relationChanges or {}) do
    local words = RELATION[change.type] or "changed the relation with"
    say({ " " .. words .. " ", META }, { change.identifier })
  end
  if h.archived ~= nil then
    say({ h.archived and " archived the issue" or " unarchived the issue", META })
  end
  if h.trashed ~= nil then
    say({ h.trashed and " deleted the issue" or " restored the issue", META })
  end
  if h.autoClosed then
    say({ " closed the issue automatically", META })
  end
  return out
end

return M
