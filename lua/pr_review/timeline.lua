-- The timeline events of the Conversation view, as the pull request page shows them between the comments: labels,
-- review requests, assignments, milestones, commits pushed, force pushes, ready and draft, closed and reopened, merged
-- and the head branch deleted; and for the issue page also a milestone removed, a title changed, the reason an issue
-- was closed, and a mention from another issue or pull request. `normalize` turns the GraphQL nodes into events,
-- `segments` into the colored pieces of one quiet line. Pure.
local hl = require("pr_review.hl")
local timefmt = require("pr_review.timefmt")

local M = {}

M.COMMIT_LIST = 5

local function login(user)
  return user and user.login or "ghost"
end

local function person(who)
  if not who then
    return "someone"
  end
  return who.login or (who.slug and ("team " .. who.slug)) or who.name or "someone"
end

-- One node as an event { kind, at, actor, ... }, or nil for a type this view does not show.
local function event_of(node)
  local type_name = node.__typename
  local base = { at = node.createdAt, actor = login(node.actor) }
  local function with(kind, fields)
    return vim.tbl_extend("force", base, { kind = kind }, fields or {})
  end
  if type_name == "LabeledEvent" or type_name == "UnlabeledEvent" then
    return with("label", {
      added = type_name == "LabeledEvent",
      label = {
        name = node.label and node.label.name or "?",
        color = node.label and node.label.color,
      },
    })
  elseif type_name == "ReviewRequestedEvent" then
    return with("review_request", { who = person(node.requestedReviewer) })
  elseif type_name == "AssignedEvent" or type_name == "UnassignedEvent" then
    return with("assign", { removed = type_name == "UnassignedEvent", who = person(node.assignee) })
  elseif type_name == "MilestonedEvent" then
    return with("milestone", { title = node.milestoneTitle })
  elseif type_name == "DemilestonedEvent" then
    return with("demilestone", { title = node.milestoneTitle })
  elseif type_name == "RenamedTitleEvent" then
    return with("renamed", { from = node.previousTitle, to = node.currentTitle })
  elseif type_name == "CrossReferencedEvent" then
    local source = node.source or {}
    return with("mention", {
      repo = source.repository and source.repository.nameWithOwner,
      number = source.number,
      title = source.title,
      pull = source.__typename == "PullRequest",
    })
  elseif type_name == "HeadRefForcePushedEvent" then
    return with("force_push", {
      before = node.beforeCommit and node.beforeCommit.abbreviatedOid,
      after = node.afterCommit and node.afterCommit.abbreviatedOid,
    })
  elseif type_name == "HeadRefDeletedEvent" then
    return with("head_deleted", { branch = node.headRefName })
  elseif type_name == "ClosedEvent" then
    return with("closed", { reason = node.stateReason })
  elseif type_name == "ReopenedEvent" then
    return with("reopened")
  elseif type_name == "ReadyForReviewEvent" then
    return with("ready")
  elseif type_name == "ConvertToDraftEvent" then
    return with("draft")
  elseif type_name == "MergedEvent" then
    return with("merged", {
      commit = node.commit and node.commit.abbreviatedOid,
      base = node.mergeRefName,
    })
  end
end

-- The `timelineItems` connection as events in order. Neighboring commits by one author become one `commits` event.
function M.normalize(connection)
  local out = {}
  for _, node in ipairs(connection and connection.nodes or {}) do
    if node.__typename == "PullRequestCommit" and node.commit then
      local commit = node.commit
      local who = commit.author and commit.author.user and commit.author.user.login
        or commit.author and commit.author.name
        or "ghost"
      local last = out[#out]
      if not (last and last.kind == "commits" and last.actor == who) then
        last = { kind = "commits", at = commit.committedDate, actor = who, commits = {} }
        out[#out + 1] = last
      end
      last.commits[#last.commits + 1] = {
        sha = commit.abbreviatedOid or "",
        headline = commit.messageHeadline or "",
      }
    else
      local event = event_of(node)
      if event then
        out[#out + 1] = event
      end
    end
  end
  return out
end

local ACTOR, QUIET, BRANCH, SHA =
  "PRReviewThreadAuthor", "PRReviewMeta", "PRReviewBranch", "PRReviewSha"

-- The pieces of an event's line, after the marker: { { text, group } }. `ctx.head` is the pull request's head branch;
-- `ctx.repo` ("owner/name") is the page's repository, so a mention from it shows as `#12`.
function M.segments(event, now, ctx)
  ctx = ctx or {}
  local s = { { event.actor, ACTOR } }
  local function add(text, group)
    s[#s + 1] = { text, group or QUIET }
  end
  local kind = event.kind
  if kind == "label" then
    add(event.added and " added the " or " removed the ")
    s[#s + 1] = { event.label.name, hl.label_group(event.label.color or "") }
    add(" label")
  elseif kind == "review_request" then
    add(" requested a review from ")
    s[#s + 1] = { event.who, ACTOR }
  elseif kind == "assign" then
    if event.who == event.actor then
      add(event.removed and " removed their assignment" or " self-assigned this")
    else
      add(event.removed and " unassigned " or " assigned ")
      s[#s + 1] = { event.who, ACTOR }
    end
  elseif kind == "milestone" then
    add(" added this to the " .. (event.title or "?") .. " milestone")
  elseif kind == "demilestone" then
    add(" removed this from the " .. (event.title or "?") .. " milestone")
  elseif kind == "renamed" then
    add(" changed the title ")
    s[#s + 1] = { event.from or "", "PRReviewMdStrike" }
    add(" to ")
    s[#s + 1] = { event.to or "", "PRReviewTitle" }
  elseif kind == "mention" then
    add(" mentioned this in ")
    local where = event.repo and event.repo ~= ctx.repo and event.repo or ""
    s[#s + 1] = { ("%s#%s"):format(where, event.number or "?"), SHA }
    if event.title then
      add(" " .. event.title, "PRReviewThreadBody")
    end
  elseif kind == "force_push" then
    add(" force-pushed the ")
    s[#s + 1] = { ctx.head or "head", BRANCH }
    add(" branch")
    if event.before and event.after then
      add(" from ")
      s[#s + 1] = { event.before, SHA }
      add(" to ")
      s[#s + 1] = { event.after, SHA }
    end
  elseif kind == "head_deleted" then
    add(" deleted the ")
    s[#s + 1] = { event.branch or ctx.head or "head", BRANCH }
    add(" branch")
  elseif kind == "closed" then
    add(
      event.reason == "NOT_PLANNED" and " closed this as not planned"
        or event.reason == "COMPLETED" and " closed this as completed"
        or " closed this"
    )
  elseif kind == "reopened" then
    add(" reopened this")
  elseif kind == "ready" then
    add(" marked this pull request as ready for review")
  elseif kind == "draft" then
    add(" marked this pull request as a draft")
  elseif kind == "merged" then
    add(" merged commit ")
    s[#s + 1] = { event.commit or "", SHA }
    add(" into ")
    s[#s + 1] = { event.base or ctx.base or "the base branch", BRANCH }
  elseif kind == "commits" then
    local n = #event.commits
    add((" added %d commit%s"):format(n, n == 1 and "" or "s"))
  end
  local when = timefmt.relative(event.at, now)
  if when ~= "" then
    add(" " .. when)
  end
  return s
end

return M
