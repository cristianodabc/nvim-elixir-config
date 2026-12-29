-- What the issue screen may do to an issue, as pure rules like pr_review.pr_state: the live state read when an action
-- starts (`normalize`), which actions apply (`available`, `unavailable`), and the plain question and outcome of each.
-- Labels, assignees, the title and the description word their questions as pull request actions do, so those come from
-- pr_state. Nothing here touches GitHub or the editor.
local pr_state = require("pr_review.pr_state")

local M = {}

local function nodes(connection)
  return connection and connection.nodes or {}
end

-- Turns the GraphQL answer of issue_api.STATE_QUERY into the state the rules read, or nil and a message.
function M.normalize(data)
  local repo = data and data.repository
  local issue = repo and repo.issue
  if not issue then
    return nil, "GitHub returned no issue"
  end
  local labels, assignees = {}, {}
  for _, label in ipairs(nodes(issue.labels)) do
    labels[#labels + 1] = label.name
  end
  for _, user in ipairs(nodes(issue.assignees)) do
    assignees[#assignees + 1] = user.login
  end
  return {
    id = issue.id,
    owner = repo.owner and repo.owner.login,
    owner_kind = repo.owner and repo.owner.__typename,
    name = repo.name,
    number = issue.number,
    title = issue.title or "",
    body = issue.body or "",
    url = issue.url,
    author = issue.author and issue.author.login or "ghost",
    viewer = data.viewer and data.viewer.login,
    state = issue.state,
    reason = issue.stateReason,
    labels = labels,
    assignees = assignees,
    milestone = issue.milestone
        and { number = issue.milestone.number, title = issue.milestone.title }
      or nil,
  }
end

-- The ways GitHub closes an issue, as its REST `state_reason` and the words for them.
M.REASONS = {
  { reason = "completed", label = "Close as completed", words = "completed" },
  { reason = "not_planned", label = "Close as not planned", words = "not planned" },
}

local function reason_words(reason)
  for _, entry in ipairs(M.REASONS) do
    if entry.reason == reason then
      return entry.words
    end
  end
  return (tostring(reason):gsub("_", " "))
end

local function always()
  return true
end

local function ref(state)
  return "#" .. state.number
end

-- Each action: the id, its phrase (for "cannot ..." and "could not ..."), the menu label and `check(state)`. The order
-- is the menu's.
M.ACTIONS = {
  { id = "comment", phrase = "comment on %s", label = "Write a comment…", check = always },
  {
    id = "close",
    phrase = "close %s",
    label = "Close the issue…",
    check = function(state)
      if state.state == "CLOSED" then
        return false, "it is already closed"
      end
      return true
    end,
  },
  {
    id = "reopen",
    phrase = "reopen %s",
    label = "Reopen the issue",
    check = function(state)
      if state.state ~= "CLOSED" then
        return false, "it is already open"
      end
      return true
    end,
  },
  { id = "title", phrase = "edit the title of %s", label = "Edit the title…", check = always },
  {
    id = "description",
    phrase = "edit the description of %s",
    label = "Edit the description…",
    check = always,
  },
  { id = "labels_add", phrase = "add labels to %s", label = "Add labels…", check = always },
  {
    id = "labels_remove",
    phrase = "remove a label from %s",
    label = "Remove a label…",
    check = function(state)
      if #state.labels == 0 then
        return false, "it has no labels"
      end
      return true
    end,
  },
  {
    id = "assignees_add",
    phrase = "assign people to %s",
    label = "Assign people…",
    check = always,
  },
  {
    id = "assignees_remove",
    phrase = "remove an assignee from %s",
    label = "Remove an assignee…",
    check = function(state)
      if #state.assignees == 0 then
        return false, "it has no assignees"
      end
      return true
    end,
  },
  {
    id = "milestone",
    phrase = "set the milestone of %s",
    label = "Set the milestone…",
    check = always,
  },
}

M.BY_ID = {}
for _, action in ipairs(M.ACTIONS) do
  M.BY_ID[action.id] = action
end

-- The actions that apply to the state, in menu order: a list of { id, label }.
function M.available(state)
  local out = {}
  for _, action in ipairs(M.ACTIONS) do
    if action.check(state) then
      out[#out + 1] = { id = action.id, label = action.label }
    end
  end
  return out
end

function M.phrase(state, id)
  return M.BY_ID[id].phrase:format(ref(state))
end

-- The message for an action that does not apply, or nil when it does.
function M.unavailable(state, id)
  local ok, why = M.BY_ID[id].check(state)
  if ok then
    return nil
  end
  return ("cannot %s: %s"):format(M.phrase(state, id), why)
end

local SHARED = {
  reopen = true,
  title = true,
  description = true,
  labels_add = true,
  labels_remove = true,
  assignees_add = true,
  assignees_remove = true,
}

-- The question a confirmation asks: it names the issue and the exact effect.
function M.confirm_text(state, id, arg)
  local n = ref(state)
  if id == "comment" then
    return ("Post this comment on %s now? It is visible to everyone at once."):format(n)
  elseif id == "close" then
    return ("Close %s as %s?"):format(n, reason_words(arg))
  elseif id == "milestone" and arg then
    return ("Set the milestone of %s to %q?"):format(n, arg.title)
  elseif id == "milestone" then
    return ("Remove %s from the milestone %q?"):format(
      n,
      state.milestone and state.milestone.title or ""
    )
  elseif SHARED[id] then
    return pr_state.confirm_text(state, id, arg)
  end
  error("no confirmation text for " .. tostring(id))
end

-- What happened, for the notification after a request succeeds.
function M.done_text(state, id, arg)
  local n = ref(state)
  if id == "comment" then
    return "comment posted on " .. n
  elseif id == "close" then
    return ("%s closed as %s"):format(n, reason_words(arg))
  elseif id == "milestone" and arg then
    return ("%s is in the milestone %s"):format(n, arg.title)
  elseif id == "milestone" then
    return ("%s has no milestone now"):format(n)
  elseif SHARED[id] then
    return pr_state.done_text(state, id, arg)
  end
  error("no done text for " .. tostring(id))
end

-- `Open`, `Closed` or `Closed as not planned`, as the issue page's state pill says it.
function M.state_label(state, reason)
  if state ~= "CLOSED" then
    return "Open"
  elseif reason == "NOT_PLANNED" then
    return "Closed as not planned"
  end
  return "Closed"
end

return M
