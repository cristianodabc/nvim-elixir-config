-- What the review tab may do to the pull request itself, as pure rules: the live state read when the actions menu opens
-- (`normalize`), which actions apply to it (`available`, `check`), the plain confirmation text of each, and the merge
-- summary with its warnings. Nothing here touches GitHub or the editor, so checks feed it fixture JSON.
local model = require("pr_review.model")

local M = {}

local function nodes(connection)
  return connection and connection.nodes or {}
end

-- Turns the GraphQL answer of pr_api.STATE_QUERY into the state the rules read. Returns nil and a message when GitHub
-- returned no pull request.
function M.normalize(data)
  local repo = data and data.repository
  local pr = repo and repo.pullRequest
  if not pr then
    return nil, "GitHub returned no pull request"
  end
  local approvals, changes = {}, {}
  for _, review in ipairs(nodes(pr.latestOpinionatedReviews)) do
    local who = review.author and review.author.login or "ghost"
    if review.state == "APPROVED" then
      approvals[#approvals + 1] = who
    elseif review.state == "CHANGES_REQUESTED" then
      changes[#changes + 1] = who
    end
  end
  local reviewers = {}
  for _, node in ipairs(nodes(pr.reviewRequests)) do
    local who = node.requestedReviewer
    if who and who.login then
      reviewers[#reviewers + 1] = { kind = "user", name = who.login }
    elseif who and who.slug then
      reviewers[#reviewers + 1] = { kind = "team", name = who.slug }
    end
  end
  local labels = {}
  for _, label in ipairs(nodes(pr.labels)) do
    labels[#labels + 1] = label.name
  end
  local assignees = {}
  for _, user in ipairs(nodes(pr.assignees)) do
    assignees[#assignees + 1] = user.login
  end
  local auto = pr.autoMergeRequest
  return {
    id = pr.id,
    owner = repo.owner and repo.owner.login,
    owner_kind = repo.owner and repo.owner.__typename,
    name = repo.name,
    number = pr.number,
    title = pr.title or "",
    body = pr.body or "",
    url = pr.url,
    author = pr.author and pr.author.login or "ghost",
    viewer = data.viewer and data.viewer.login,
    state = pr.state,
    draft = pr.isDraft == true,
    base = pr.baseRefName,
    head = pr.headRefName,
    head_sha = pr.headRefOid,
    mergeable = pr.mergeable,
    merge_state = pr.mergeStateStatus,
    review_decision = pr.reviewDecision,
    in_queue = pr.isInMergeQueue == true,
    approvals = approvals,
    changes = changes,
    reviewers = reviewers,
    labels = labels,
    assignees = assignees,
    checks = model.checks(pr),
    methods = {
      MERGE = repo.mergeCommitAllowed == true,
      SQUASH = repo.squashMergeAllowed == true,
      REBASE = repo.rebaseMergeAllowed == true,
    },
    auto_merge_allowed = repo.autoMergeAllowed == true,
    auto_merge = auto
        and { method = auto.mergeMethod, by = auto.enabledBy and auto.enabledBy.login }
      or nil,
  }
end

M.METHODS = {
  { method = "MERGE", label = "a merge commit", menu = "Create a merge commit" },
  { method = "SQUASH", label = "squash", menu = "Squash and merge" },
  { method = "REBASE", label = "rebase", menu = "Rebase and merge" },
}

-- The merge methods the repository allows, in the order GitHub lists them.
function M.merge_methods(state)
  local out = {}
  for _, entry in ipairs(M.METHODS) do
    if state.methods[entry.method] then
      out[#out + 1] = entry
    end
  end
  return out
end

function M.method_label(method)
  for _, entry in ipairs(M.METHODS) do
    if entry.method == method then
      return entry.label
    end
  end
  return tostring(method):lower()
end

-- Whether the merge is better done by auto-merge: the repository allows it, it is not on yet, and the checks have not
-- finished or the repository's rules still block the merge.
function M.auto_merge_offer(state)
  return state.auto_merge_allowed
    and state.auto_merge == nil
    and (state.checks.pending > 0 or state.merge_state == "BLOCKED")
end

local function ref(state)
  return "#" .. state.number
end

local function closed_reason(state)
  if state.state == "MERGED" then
    return "it is already merged"
  end
  return "it is closed"
end

local function open_only(state)
  if state.state ~= "OPEN" then
    return false, closed_reason(state)
  end
  return true
end

-- Each action: the id, its `phrase` (a template naming the pull request, for "cannot ..." and "could not ..."), the menu
-- label, and `check(state)` returning true, or false and why. The order is the order of the menu.
M.ACTIONS = {
  {
    id = "merge",
    phrase = "merge %s",
    label = function(state)
      return ("Merge into %s…"):format(state.base)
    end,
    check = function(state)
      if state.state ~= "OPEN" then
        return false, closed_reason(state)
      elseif state.draft then
        return false, "it is a draft; mark it ready for review first"
      elseif #M.merge_methods(state) == 0 then
        return false, "the repository allows no merge method"
      end
      return true
    end,
  },
  {
    id = "disable_auto_merge",
    phrase = "disable auto-merge on %s",
    label = function()
      return "Disable auto-merge"
    end,
    check = function(state)
      if state.state ~= "OPEN" then
        return false, closed_reason(state)
      elseif not state.auto_merge then
        return false, "auto-merge is not enabled"
      end
      return true
    end,
  },
  {
    id = "update",
    phrase = "update the branch of %s",
    label = function(state)
      return ("Update the branch (merge %s into %s)"):format(state.base, state.head)
    end,
    check = function(state)
      if state.state ~= "OPEN" then
        return false, closed_reason(state)
      elseif state.mergeable == "CONFLICTING" then
        return false,
          ("it conflicts with %s; resolve the conflicts locally first"):format(state.base)
      end
      return true
    end,
  },
  {
    id = "ready",
    phrase = "mark %s ready for review",
    label = function()
      return "Mark ready for review and request reviewers…"
    end,
    check = function(state)
      if state.state ~= "OPEN" then
        return false, closed_reason(state)
      elseif not state.draft then
        return false, "it is not a draft"
      end
      return true
    end,
  },
  {
    id = "draft",
    phrase = "convert %s to a draft",
    label = function()
      return "Convert to draft"
    end,
    check = function(state)
      if state.state ~= "OPEN" then
        return false, closed_reason(state)
      elseif state.draft then
        return false, "it is already a draft"
      end
      return true
    end,
  },
  {
    id = "request_reviewers",
    phrase = "request reviewers on %s",
    label = function()
      return "Request reviewers…"
    end,
    check = open_only,
  },
  {
    id = "remove_reviewer",
    phrase = "remove a reviewer from %s",
    label = function()
      return "Remove a requested reviewer…"
    end,
    check = function(state)
      if state.state ~= "OPEN" then
        return false, closed_reason(state)
      elseif #state.reviewers == 0 then
        return false, "no review is requested"
      end
      return true
    end,
  },
  {
    id = "close",
    phrase = "close %s",
    label = function()
      return "Close the pull request"
    end,
    check = function(state)
      if state.state == "CLOSED" then
        return false, "it is already closed"
      elseif state.state == "MERGED" then
        return false, "it is already merged"
      end
      return true
    end,
  },
  {
    id = "reopen",
    phrase = "reopen %s",
    label = function()
      return "Reopen the pull request"
    end,
    check = function(state)
      if state.state == "MERGED" then
        return false, "it is merged and cannot be reopened"
      elseif state.state == "OPEN" then
        return false, "it is already open"
      end
      return true
    end,
  },
  {
    id = "labels_add",
    phrase = "add labels to %s",
    label = function()
      return "Add labels…"
    end,
    check = function()
      return true
    end,
  },
  {
    id = "labels_remove",
    phrase = "remove a label from %s",
    label = function()
      return "Remove a label…"
    end,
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
    label = function()
      return "Assign people…"
    end,
    check = function()
      return true
    end,
  },
  {
    id = "assignees_remove",
    phrase = "remove an assignee from %s",
    label = function()
      return "Remove an assignee…"
    end,
    check = function(state)
      if #state.assignees == 0 then
        return false, "it has no assignees"
      end
      return true
    end,
  },
  {
    id = "title",
    phrase = "edit the title of %s",
    label = function()
      return "Edit the title…"
    end,
    check = function()
      return true
    end,
  },
  {
    id = "description",
    phrase = "edit the description of %s",
    label = function()
      return "Edit the description…"
    end,
    check = function()
      return true
    end,
  },
}

M.BY_ID = {}
for _, action in ipairs(M.ACTIONS) do
  M.BY_ID[action.id] = action
end

-- Whether an action applies to the state: true, or false and why.
function M.check(state, id)
  return M.BY_ID[id].check(state)
end

-- The actions that apply to the state, in menu order: a list of { id, label }.
function M.available(state)
  local out = {}
  for _, action in ipairs(M.ACTIONS) do
    if action.check(state) then
      out[#out + 1] = { id = action.id, label = action.label(state) }
    end
  end
  return out
end

-- "merge #7", "mark #7 ready for review": the action as a phrase, for "cannot ..." and "could not ...".
function M.phrase(state, id)
  local action = M.BY_ID[id]
  return (action and action.phrase or "enable auto-merge on %s"):format(ref(state))
end

-- The message for an action that does not apply, or nil when it does.
function M.unavailable(state, id)
  local ok, why = M.check(state, id)
  if ok then
    return nil
  end
  return ("cannot %s: %s"):format(M.phrase(state, id), why)
end

local function list(names)
  return table.concat(names, ", ")
end

local function reviewer_names(reviewers)
  local out = {}
  for _, who in ipairs(reviewers) do
    out[#out + 1] = who.kind == "team" and ("team " .. who.name) or who.name
  end
  return out
end

M.reviewer_names = reviewer_names

-- The plain question a confirmation asks: it names the pull request and the exact effect. `arg` carries what the
-- action was given: the merge method, the reviewers, the label or the person.
function M.confirm_text(state, id, arg)
  local n = ref(state)
  if id == "merge" then
    return ("Merge %s into %s with %s?"):format(n, state.base, M.method_label(arg))
  elseif id == "auto_merge" then
    return ("Enable auto-merge on %s into %s with %s? It merges once checks and reviews pass."):format(
      n,
      state.base,
      M.method_label(arg)
    )
  elseif id == "disable_auto_merge" then
    return ("Disable auto-merge on %s?"):format(n)
  elseif id == "update" then
    return ("Update the branch of %s by merging %s into %s?"):format(n, state.base, state.head)
  elseif id == "ready" and arg and #arg > 0 then
    return ("Mark %s ready for review, then request a review from %s? They and code owners are notified."):format(
      n,
      list(reviewer_names(arg))
    )
  elseif id == "ready" then
    return ("Mark %s ready for review? Reviewers and code owners are notified."):format(n)
  elseif id == "draft" then
    return ("Convert %s to a draft? It cannot be merged until it is ready again."):format(n)
  elseif id == "close" then
    return ("Close %s without merging?"):format(n)
  elseif id == "reopen" then
    return ("Reopen %s?"):format(n)
  elseif id == "request_reviewers" then
    return ("Request a review on %s from %s?"):format(n, list(reviewer_names(arg)))
  elseif id == "remove_reviewer" then
    return ("Remove the review request for %s from %s?"):format(list(reviewer_names({ arg })), n)
  elseif id == "labels_add" then
    return ("Add %s to %s?"):format(
      #arg == 1 and ("the label " .. arg[1]) or ("the labels " .. list(arg)),
      n
    )
  elseif id == "labels_remove" then
    return ("Remove the label %s from %s?"):format(arg, n)
  elseif id == "assignees_add" then
    return ("Assign %s to %s?"):format(list(arg), n)
  elseif id == "assignees_remove" then
    return ("Remove %s as an assignee of %s?"):format(arg, n)
  elseif id == "title" then
    return ("Change the title of %s to %q?"):format(n, arg)
  elseif id == "description" then
    local count = select(2, arg:gsub("\n", "")) + 1
    return ("Replace the description of %s with the new text (%d line%s)?"):format(
      n,
      arg == "" and 0 or count,
      count == 1 and "" or "s"
    )
  end
  error("no confirmation text for " .. tostring(id))
end

-- What happened, for the notification after a request succeeds.
function M.done_text(state, id, arg)
  local n = ref(state)
  if id == "merge" then
    return ("merged %s into %s with %s"):format(n, state.base, M.method_label(arg))
  elseif id == "auto_merge" then
    return ("auto-merge enabled on %s (%s)"):format(n, M.method_label(arg))
  elseif id == "disable_auto_merge" then
    return ("auto-merge disabled on %s"):format(n)
  elseif id == "update" then
    return ("updating the branch of %s: GitHub is merging %s into %s"):format(
      n,
      state.base,
      state.head
    )
  elseif id == "ready" and arg and #arg > 0 then
    return ("%s is ready for review; review requested from %s"):format(n, list(reviewer_names(arg)))
  elseif id == "ready" then
    return n .. " is ready for review"
  elseif id == "draft" then
    return n .. " is a draft"
  elseif id == "close" then
    return n .. " closed"
  elseif id == "reopen" then
    return n .. " reopened"
  elseif id == "request_reviewers" then
    return ("review requested on %s from %s"):format(n, list(reviewer_names(arg)))
  elseif id == "remove_reviewer" then
    return ("review request for %s removed from %s"):format(list(reviewer_names({ arg })), n)
  elseif id == "labels_add" then
    return ("added %s to %s"):format(list(arg), n)
  elseif id == "labels_remove" then
    return ("removed the label %s from %s"):format(arg, n)
  elseif id == "assignees_add" then
    return ("assigned %s to %s"):format(list(arg), n)
  elseif id == "assignees_remove" then
    return ("removed %s as an assignee of %s"):format(arg, n)
  elseif id == "title" then
    return ("title of %s changed"):format(n)
  elseif id == "description" then
    return ("description of %s changed"):format(n)
  end
  error("no done text for " .. tostring(id))
end

-- What stands in the way of a clean merge, as plain sentences. An empty list means nothing does. A merge with any of
-- these needs a second, explicit confirmation.
function M.merge_warnings(state)
  local out = {}
  local checks = state.checks
  if checks.failed > 0 then
    out[#out + 1] = ("checks are failing (%d of %d failed)"):format(checks.failed, checks.total)
  end
  if checks.pending > 0 then
    out[#out + 1] = ("checks are not done (%d of %d still running)"):format(
      checks.pending,
      checks.total
    )
  end
  if #state.changes > 0 then
    out[#out + 1] = "changes are requested by " .. list(state.changes)
  elseif state.review_decision == "CHANGES_REQUESTED" then
    out[#out + 1] = "changes are requested"
  end
  if #state.approvals == 0 then
    out[#out + 1] = "nobody has approved it yet"
  elseif state.review_decision == "REVIEW_REQUIRED" then
    out[#out + 1] = "a required review is still missing"
  end
  if state.mergeable == "CONFLICTING" or state.merge_state == "DIRTY" then
    out[#out + 1] = ("it conflicts with %s"):format(state.base)
  elseif state.mergeable == "UNKNOWN" then
    out[#out + 1] = "GitHub has not finished checking whether it conflicts"
  end
  if state.merge_state == "BEHIND" then
    out[#out + 1] = ("the branch is behind %s"):format(state.base)
  elseif state.merge_state == "BLOCKED" then
    out[#out + 1] =
      "the repository's rules block the merge (required checks or reviews are not met)"
  end
  return out
end

local MERGEABLE = {
  MERGEABLE = "no conflicts",
  CONFLICTING = "conflicts",
  UNKNOWN = "not known yet",
}

-- The lines shown before a merge: the current state, then the warnings. Returns { lines, warn } where `warn` lists the
-- rows (1-based) to highlight as warnings.
function M.merge_summary(state, warnings)
  warnings = warnings or M.merge_warnings(state)
  local lines = {
    ("Merge %s into %s: %s"):format(ref(state), state.base, state.title),
    "",
    ("  Approvals          %s"):format(#state.approvals > 0 and list(state.approvals) or "none"),
    ("  Changes requested  %s"):format(#state.changes > 0 and list(state.changes) or "none"),
    ("  Checks             %s"):format((model.checks_text(state.checks):gsub("^checks: ", ""))),
    ("  Mergeable          %s"):format(
      MERGEABLE[state.mergeable] or tostring(state.mergeable):lower()
    ),
    ("  Merge state        %s"):format(tostring(state.merge_state):lower()),
  }
  if state.review_decision then
    lines[#lines + 1] = ("  Review decision    %s"):format(
      (state.review_decision:lower():gsub("_", " "))
    )
  end
  if state.auto_merge then
    lines[#lines + 1] = ("  Auto-merge         on (%s)"):format(
      M.method_label(state.auto_merge.method)
    )
  end
  local warn = {}
  if #warnings > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "WARNING"
    warn[#warn + 1] = #lines
    for _, text in ipairs(warnings) do
      lines[#lines + 1] = "  ! " .. text
      warn[#warn + 1] = #lines
    end
  end
  return { lines = lines, warn = warn }
end

-- The second confirmation's question, naming every warning.
function M.warning_text(state, warnings)
  return ("WARNING: %s. Merge %s anyway?"):format(table.concat(warnings, "; "), ref(state))
end

return M
