-- One issue, laid out like Linear's page: the title and identifier, the properties, the description as markdown, the
-- sub-issues and related issues, then the comments and the history in time order. `normalize` and `build` are pure;
-- linear.screen draws the result.
local activity = require("linear.activity")
local conversation = require("pr_review.conversation")
local filters = require("linear.filters")
local marks = require("linear.marks")
local timefmt = require("pr_review.timefmt")

local M = {}

local META = "PRReviewMeta"

local function nodes(connection)
  return connection and connection.nodes or {}
end

-- The headings of the related issues in Linear's words, by relation type and side.
local RELATIONS = {
  { "blocked_by", "Blocked by" },
  { "blocks", "Blocks" },
  { "related", "Related" },
  { "duplicate_of", "Duplicate of" },
  { "duplicated_by", "Duplicated by" },
}

local function relations(node)
  local out = {}
  local function add(kind, issue)
    if issue then
      out[kind] = out[kind] or {}
      table.insert(out[kind], issue)
    end
  end
  for _, relation in ipairs(nodes(node.relations)) do
    local kind = relation.type
    add(
      kind == "blocks" and "blocks" or kind == "duplicate" and "duplicate_of" or "related",
      relation.relatedIssue
    )
  end
  for _, relation in ipairs(nodes(node.inverseRelations)) do
    local kind = relation.type
    add(
      kind == "blocks" and "blocked_by" or kind == "duplicate" and "duplicated_by" or "related",
      relation.issue
    )
  end
  return out
end

local function commenter(c)
  return c.externalUser and c.externalUser.displayName or activity.actor(c.user, c.botActor)
end

-- The activity in time order: { kind = "comment", at, comment } and { kind = "event", at, actor, segments, key }. The
-- creation is the first event.
local function entries_of(node, scale)
  local out = {}
  local function add(entry)
    entry.seq = #out + 1
    out[#out + 1] = entry
  end
  add({
    kind = "event",
    key = "event:created",
    at = node.createdAt,
    actor = activity.actor(node.creator, node.botActor),
    segments = { { " created the issue", META } },
  })
  for _, h in ipairs(nodes(node.history)) do
    for i, segments in ipairs(activity.changes(h, scale)) do
      add({
        kind = "event",
        key = ("event:%s:%d"):format(h.id, i),
        at = h.createdAt,
        actor = activity.actor(h.actor, h.botActor),
        segments = segments,
      })
    end
  end
  for _, c in ipairs(nodes(node.comments)) do
    add({
      kind = "comment",
      key = "comment:" .. c.id,
      at = c.createdAt,
      comment = {
        author = commenter(c),
        body = c.body or "",
        edited = c.editedAt ~= nil,
        reply = c.parent ~= nil,
        reply_to = c.parent and activity.person(c.parent.user),
        url = c.url,
      },
    })
  end
  table.sort(out, function(a, b)
    if a.at ~= b.at then
      return a.at < b.at
    end
    return a.seq < b.seq
  end)
  return out
end

-- The Issue node as the page keeps it.
function M.normalize(node)
  local scale = node.team and node.team.issueEstimationType
  return {
    id = node.id,
    identifier = node.identifier,
    title = node.title,
    url = node.url,
    body = vim.trim(node.description or ""),
    state = node.state,
    priority = node.priority,
    assignee = activity.person(node.assignee),
    labels = nodes(node.labels),
    project = node.project,
    cycle = activity.cycle(node.cycle),
    estimate = activity.estimate(node.estimate, scale),
    due = node.dueDate,
    parent = node.parent,
    children = nodes(node.children),
    more_children = node.children and node.children.pageInfo and node.children.pageInfo.hasNextPage,
    relations = relations(node),
    comment_count = #nodes(node.comments),
    entries = entries_of(node, scale),
    more = node.more,
    updated_at = node.updatedAt,
  }
end

local LABEL_WIDTH = 10

-- Lays the page out. `opts`: now, width, and `error`, a failed refresh said above the issue. Returns { lines, marks,
-- items }: `items[row]` is { kind = "head" | "body" | "comment" | "event" | "link", key, ... }. A "link" is another
-- issue and has its `identifier` and `url`; so does the project's row, with only a `url`.
function M.build(issue, opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local w = conversation.writer(opts.width)
  local HEAD = { kind = "head", key = "head" }

  -- One issue as a row that `<cr>` opens.
  local function link(prefix, other, key)
    local mark, group = marks.status(other.state)
    local pieces = { prefix }
    vim.list_extend(pieces, marks.priority(other.priority))
    vim.list_extend(pieces, {
      { " " .. mark .. " ", group },
      { other.identifier, "PRReviewSha" },
      { "  " .. other.title },
    })
    local who = activity.person(other.assignee)
    if who then
      pieces[#pieces + 1] = { "  " .. who, "PRReviewThreadAuthor" }
    end
    w.segments(pieces, {
      kind = "link",
      key = key .. ":" .. other.id,
      identifier = other.identifier,
      url = other.url,
    })
  end

  if opts.error then
    w.add(" Could not refresh: " .. opts.error, "PRReviewFail")
    w.add("")
  end
  w.segments({ { " " .. issue.title, "PRReviewTitle" }, { "  " .. issue.identifier, META } }, HEAD)
  w.add(" Updated " .. timefmt.relative(issue.updated_at, now), META, HEAD)
  w.add("")

  local function property(label, segments, item)
    local row = { { " " .. label .. (" "):rep(LABEL_WIDTH - #label + 1), META } }
    vim.list_extend(row, segments)
    w.segments(row, item or { kind = "property", key = "property:" .. label })
  end
  local function plain(label, text, none)
    property(label, { text and { text } or { none, META } })
  end
  local mark, group = marks.status(issue.state)
  property("Status", { { mark .. " ", group }, { issue.state.name } })
  local priority = marks.priority(issue.priority)
  priority[#priority + 1] = { " " .. (filters.PRIORITY[issue.priority] or "No priority") }
  property("Priority", priority)
  property(
    "Assignee",
    { issue.assignee and { issue.assignee, "PRReviewThreadAuthor" } or { "Unassigned", META } }
  )
  local labels = {}
  for i, label in ipairs(issue.labels) do
    labels[#labels + 1] = { i > 1 and "  " or "" }
    labels[#labels + 1] = { label.name, marks.color(label.color) }
  end
  property("Labels", #labels > 0 and labels or { { "None", META } })
  if issue.project then
    property("Project", { { issue.project.name } }, {
      kind = "property",
      key = "property:Project",
      url = issue.project.url,
    })
  else
    plain("Project", nil, "None")
  end
  plain("Cycle", issue.cycle, "None")
  plain("Estimate", issue.estimate, "None")
  plain("Due date", issue.due, "None")
  if issue.parent then
    link({ " Parent" .. (" "):rep(LABEL_WIDTH - 5), META }, issue.parent, "parent")
  end

  w.add("")
  local BODY = { kind = "body", key = "body" }
  w.add(" Description", "PRReviewSection", BODY)
  if issue.body ~= "" then
    w.markdown(issue.body, 2, BODY)
  else
    w.add("  No description.", META, BODY)
  end

  if #issue.children > 0 then
    local done = 0
    for _, child in ipairs(issue.children) do
      if child.state.type == "completed" then
        done = done + 1
      end
    end
    w.add("")
    w.segments({
      { " Sub-issues", "PRReviewSection" },
      { ("  %d/%d done"):format(done, #issue.children), META },
      { issue.more_children and " (first 50)" or "", META },
    })
    for _, child in ipairs(issue.children) do
      link({ "  " }, child, "child")
    end
  end
  for _, kind in ipairs(RELATIONS) do
    local others = issue.relations[kind[1]]
    if others then
      w.add("")
      w.add(" " .. kind[2], "PRReviewSection")
      for _, other in ipairs(others) do
        link({ "  " }, other, kind[1])
      end
    end
  end

  w.add("")
  w.segments({
    { " Activity", "PRReviewSection" },
    {
      ("  %d comment%s"):format(issue.comment_count, issue.comment_count == 1 and "" or "s"),
      META,
    },
  })
  if issue.more then
    w.add("  Older activity is not shown; gx opens the issue in Linear.", META)
  end
  for e, entry in ipairs(issue.entries) do
    local when = timefmt.relative(entry.at, now)
    if entry.kind == "event" then
      local row = { { "  · ", META }, { entry.actor, "PRReviewThreadAuthor" } }
      vim.list_extend(row, entry.segments)
      row[#row + 1] = { " · " .. when, META }
      w.segments(row, { kind = "event", key = entry.key })
    else
      local c = entry.comment
      local item = { kind = "comment", key = entry.key, url = c.url }
      local verb = not c.reply and " commented "
        or c.reply_to and (" replied to %s "):format(c.reply_to)
        or " replied "
      if w.lines[#w.lines] ~= "" then
        w.add("")
      end
      w.segments({
        { "  ● ", META },
        { c.author, "PRReviewThreadAuthor" },
        { verb .. when .. (c.edited and " · edited" or ""), META },
      }, item)
      w.markdown(c.body, 4, item)
      if issue.entries[e + 1] then
        w.add("")
      end
    end
  end
  return { lines = w.lines, marks = w.marks, items = w.items }
end

return M
