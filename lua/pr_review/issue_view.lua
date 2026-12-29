-- The issue page of the issue screen, laid out like GitHub's issue page and drawn like the pull request Conversation
-- view, with its writer, comment cards and event rows (pr_review.conversation): the title with `#number`, the state
-- pill and `alice opened this issue 3 days ago · 4 comments`, the facts (Assignees, Labels in their own color,
-- Milestone), the description as markdown with its reactions, the comments and timeline events in time order, then the
-- action box GitHub ends the page with (comment, close or reopen, the rest), each run from its row with `<cr>`.
-- `normalize` and `build` are pure.
local conversation = require("pr_review.conversation")
local header = require("pr_review.header")
local icons = require("pr_review.icons")
local issue_list = require("pr_review.issue_list")
local issue_state = require("pr_review.issue_state")
local timefmt = require("pr_review.timefmt")

local M = {}

local function nodes(connection)
  return connection and connection.nodes or {}
end

-- The GraphQL Issue node as the page keeps it: the Conversation view's comments, events and description, plus the
-- issue's own facts.
function M.normalize(node)
  local data = conversation.normalize(node)
  local labels, assignees = {}, {}
  for _, label in ipairs(nodes(node.labels)) do
    labels[#labels + 1] = { name = label.name, color = label.color }
  end
  for _, user in ipairs(nodes(node.assignees)) do
    assignees[#assignees + 1] = user.login
  end
  data.id = node.id
  data.number = node.number
  data.title = node.title or ""
  data.url = node.url
  data.state = node.state
  data.reason = node.stateReason
  data.association = node.authorAssociation
  data.edited = node.lastEditedAt ~= nil
  data.labels = labels
  data.assignees = assignees
  data.milestone = node.milestone and node.milestone.title or nil
  data.comment_count = node.comments and node.comments.totalCount or #data.comments
  data.reactions = conversation.reactions_of(node.reactionGroups)
  return data
end

-- The rows of the action box: { action, key, label }. The keys are the issue screen's own (pr_review.issue_keymap).
function M.actions(issue)
  return {
    { action = "comment", key = "gn", label = "Write a comment" },
    issue.state == "CLOSED" and { action = "reopen", key = "x", label = "Reopen the issue" }
      or { action = "close", key = "x", label = "Close the issue (as completed or not planned)" },
    { action = "menu", key = "A", label = "Labels, assignees, milestone, title, description" },
  }
end

-- Lays the page out. `opts`: now (the clock), width, `error` (the last failed action, kept on the page until the next
-- one goes through). Returns { lines, marks, items, entries }: `items[row]` is { kind = "head" | "body" | "comment" |
-- "event" | "issue_action", ... }.
function M.build(issue, opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local w = conversation.writer(opts.width)
  local HEAD = { kind = "head", key = "head" }
  local BODY = { kind = "body", key = "body" }
  w.segments(
    { { " " .. issue.title, "PRReviewTitle" }, { "  #" .. issue.number, "PRReviewMeta" } },
    HEAD
  )
  local icon, group = issue_list.state_icon(issue.state, issue.reason)
  local opened = timefmt.relative(issue.created_at, now)
  local count = issue.comment_count or #issue.comments
  w.segments({
    { " " },
    { icons.get(icon) .. " " .. issue_state.state_label(issue.state, issue.reason), group },
    { "  " },
    { issue.author, "PRReviewThreadAuthor" },
    { " opened this issue" .. (opened ~= "" and (" " .. opened) or ""), "PRReviewMeta" },
    { (" · %d comment%s"):format(count, count == 1 and "" or "s"), "PRReviewMeta" },
  }, HEAD)
  local facts = header.facts({
    assignees = issue.assignees,
    labels = issue.labels,
    milestone = issue.milestone,
  }, opts.width)
  if #facts.lines > 0 then
    w.add("", nil, HEAD)
    w.block(facts, HEAD)
  end
  w.add("")
  w.add(" Description", "PRReviewSection", BODY)
  if issue.body ~= "" then
    w.markdown(issue.body, 2, BODY)
  else
    w.add("  No description provided.", "PRReviewMeta", BODY)
  end
  conversation.add_reactions(w.segments, issue, BODY)
  w.add("")
  local entries = conversation.items({ threads = {} }, issue)
  w.add(
    (" Conversation  %d"):format(#issue.comments) .. (issue.truncated and " (first 100)" or ""),
    "PRReviewSection"
  )
  if #entries == 0 then
    w.add("  No comments yet.", "PRReviewMeta")
  end
  local repo = issue.repo
  for e, entry in ipairs(entries) do
    if entry.kind == "event" then
      conversation.add_event(w, entry, now, { repo = repo })
    else
      conversation.add_comment(w, entry.comment, now, issue.author)
    end
    local nxt = entries[e + 1]
    if not (entry.kind == "event" and nxt and nxt.kind == "event") then
      w.add("")
    end
  end
  if w.lines[#w.lines] ~= "" then
    w.add("")
  end
  w.add(" ──────────", "PRReviewMeta")
  for _, row in ipairs(M.actions(issue)) do
    local item = { kind = "issue_action", key = "action:" .. row.action, action = row.action }
    w.segments({
      { "  " },
      { ("%-3s"):format(row.key), "PRReviewHintKey" },
      { " " .. row.label },
    }, item)
  end
  if opts.error then
    w.add("")
    w.add(" ! " .. opts.error, "PRReviewFail", { kind = "error", key = "error" })
  end
  return { lines = w.lines, marks = w.marks, items = w.items, entries = entries }
end

return M
